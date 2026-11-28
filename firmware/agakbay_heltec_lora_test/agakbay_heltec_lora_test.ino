#include <Arduino.h>
#include "LoRaWan_APP.h"
#include <Wire.h>
#include "HT_SSD1306Wire.h"

// Same requirement as the main firmware: the V4's external amplifier is only
// switched on when Tools -> "LoRa FEM Type" is set (V4.2 = USE_GC1109_PA).
#if defined(WIFI_LORA_32_V4) && !defined(USE_GC1109_PA) && !defined(USE_KCT8103L_PA)
#error "Set Tools -> LoRa FEM Type to USE_GC1109_PA (V4.2) or USE_KCT8103L_PA (V4.3)"
#endif

// ============================================================
// STEP 1 TEST: two boards, LoRa only — no phone, no BLE.
// Flash this SAME file to both Heltec boards, changing only
// DEVICE_ID below before each upload ("A" on board 1, "B" on
// board 2). Each board sends a ping every few seconds and
// listens the rest of the time, so you can watch both boards
// hear each other over Serial and on the OLED.
// ============================================================

// Change this one line per board before flashing.
#define DEVICE_ID "A" // <-- set to "B" on the second board

// Keep this matched to the antenna band and identical on both boards.
// 923.2 MHz: inside the Philippines LoRa band (920-925 MHz, AS923) and away
// from 915 MHz, which sits on the edge of the band phones transmit in
// (LTE/GSM band 8 uplink, 880-915 MHz) -- nearby phones, including the one
// paired over Bluetooth, raise the noise floor there and deafen the receiver.
// To compare, set this back to 915000000 on BOTH boards.
#define RF_FREQUENCY 923200000 // Hz - starting frequency only, see below

// Field test aid: press the PRG button to cycle through these frequencies
// without reflashing. BOTH boards must show the same MHz on screen to hear
// each other. Compare Noise and Rcvd on each to find the quietest channel.
const uint32_t testFrequencies[] = {923200000, 920400000, 915000000};
const int testFrequencyCount = sizeof(testFrequencies) / sizeof(testFrequencies[0]);
int testFrequencyIndex = 0;
uint32_t currentFrequency = RF_FREQUENCY;
#define PRG_BUTTON_PIN 0
bool prgWasPressed = false;
unsigned long prgLastChangeMs = 0;
#define TX_OUTPUT_POWER 22 // dBm - same as the main firmware, so range results match
#define LORA_BANDWIDTH 0 // 0: 125 kHz
#define LORA_SPREADING_FACTOR 12 // longest-range setting; slower packets
#define LORA_CODINGRATE 1 // 1: 4/5
#define LORA_PREAMBLE_LENGTH 8
#define LORA_SYMBOL_TIMEOUT 0
#define LORA_FIX_LENGTH_PAYLOAD_ON false
#define LORA_IQ_INVERSION_ON false
#define RX_TIMEOUT_VALUE 0 // continuous receive; required for long SF12 packets
#define BUFFER_SIZE 64

static SSD1306Wire display(0x3c, 500000, SDA_OLED, SCL_OLED, GEOMETRY_128_64, RST_OLED);

char txBuffer[BUFFER_SIZE];
char rxBuffer[BUFFER_SIZE];
static RadioEvents_t RadioEvents;

enum RadioState { STATE_TX, STATE_RX };
RadioState state = STATE_RX;

int sentCount = 0;
int receivedCount = 0;
String lastReceived = "";
int16_t lastRssi = 0;
int8_t lastSnr = 0;
int rxErrorCount = 0;
// Background noise level heard with no packet on air. Healthy: about -115
// to -125 dBm. Much higher (e.g. -100) means local interference is
// drowning out weak packets.
int16_t noiseFloor = 0;
int16_t noiseWindowMin = 0;
unsigned long lastNoiseSampleMs = 0;
unsigned long noiseWindowStartMs = 0;
unsigned long lastTxMs = 0;
const unsigned long txIntervalMs = 6000;
const unsigned long unitBStartDelayMs = 3000;

// Heltec's library switches the GC1109 into transmit mode (GPIO46 HIGH) on
// every send but never back to receive, so do it here before listening.
void startRx() {
#if defined(USE_GC1109_PA)
  pinMode(46, OUTPUT);
  digitalWrite(46, LOW);
#endif
  Radio.Rx(RX_TIMEOUT_VALUE);
}

void VextOn() {
  pinMode(Vext, OUTPUT);
  digitalWrite(Vext, LOW);
}

void updateDisplay() {
  display.clear();
  display.setTextAlignment(TEXT_ALIGN_LEFT);
  display.setFont(ArialMT_Plain_10);
  display.drawString(0, 0, "Unit " DEVICE_ID "  " +
                               String(currentFrequency / 100000 / 10.0, 1) + " MHz");
  display.drawString(0, 13, "Sent " + String(sentCount) + "  Rcvd " +
                                String(receivedCount) + "  Err " +
                                String(rxErrorCount));
  display.drawString(0, 26, "Noise: " +
                                (noiseFloor != 0 ? String(noiseFloor) + " dBm"
                                                 : String("--")));
  if (lastReceived.length() > 0) {
    display.drawString(0, 39, "RSSI " + String(lastRssi) + "  SNR " +
                                  String(lastSnr));
    display.drawString(0, 52, "Last: " + lastReceived.substring(13));
  }
  display.display();
}

void OnTxDone(void) {
  Serial.println("TX done");
  sentCount++;
  updateDisplay();
  state = STATE_RX;
  startRx();
}

void OnTxTimeout(void) {
  Serial.println("TX timeout");
  Radio.Sleep();
  state = STATE_RX;
  startRx();
}

void OnRxDone(uint8_t *payload, uint16_t size, int16_t rssi, int8_t snr) {
  Radio.Sleep();
  uint16_t len = size < BUFFER_SIZE - 1 ? size : BUFFER_SIZE - 1;
  memcpy(rxBuffer, payload, len);
  rxBuffer[len] = '\0';
  lastReceived = String(rxBuffer);
  lastRssi = rssi;
  lastSnr = snr;
  receivedCount++;
  Serial.printf("RX: \"%s\"  RSSI=%d  SNR=%d\n", rxBuffer, rssi, snr);
  updateDisplay();
  state = STATE_RX;
  startRx();
}

void OnRxTimeout(void) {
  state = STATE_RX;
  startRx();
}

void OnRxError(void) {
  // A packet that was heard but arrived corrupted (CRC error). Rising
  // errors while walking away = packets reach the board but get garbled.
  rxErrorCount++;
  Serial.println("RX error");
  updateDisplay();
  state = STATE_RX;
  startRx();
}

void setup() {
  Serial.begin(115200);
  delay(500);

  VextOn();
  delay(100);
  display.init();
  display.setFont(ArialMT_Plain_10);
  updateDisplay();

  Mcu.begin(HELTEC_BOARD, SLOW_CLK_TPYE);

  RadioEvents.TxDone = OnTxDone;
  RadioEvents.TxTimeout = OnTxTimeout;
  RadioEvents.RxDone = OnRxDone;
  RadioEvents.RxTimeout = OnRxTimeout;
  RadioEvents.RxError = OnRxError;

  Radio.Init(&RadioEvents);
  pinMode(PRG_BUTTON_PIN, INPUT_PULLUP);
  Radio.SetChannel(currentFrequency);
  Radio.SetTxConfig(MODEM_LORA, TX_OUTPUT_POWER, 0, LORA_BANDWIDTH,
                     LORA_SPREADING_FACTOR, LORA_CODINGRATE,
                     LORA_PREAMBLE_LENGTH, LORA_FIX_LENGTH_PAYLOAD_ON,
                     true, 0, 0, LORA_IQ_INVERSION_ON, 3000);
  Radio.SetRxConfig(MODEM_LORA, LORA_BANDWIDTH, LORA_SPREADING_FACTOR,
                     LORA_CODINGRATE, 0, LORA_PREAMBLE_LENGTH,
                     LORA_SYMBOL_TIMEOUT, LORA_FIX_LENGTH_PAYLOAD_ON,
                     0, true, 0, 0, LORA_IQ_INVERSION_ON, true);

  Serial.println("LoRa ping-pong test ready - unit " DEVICE_ID);
  state = STATE_RX;
  startRx();
  // Keep the two units' periodic transmissions apart to reduce collisions.
  // Unit A's first send is due now; unit B starts three seconds later.
  const unsigned long startDelay = DEVICE_ID[0] == 'B' ? unitBStartDelayMs : 0;
  lastTxMs = millis() - txIntervalMs + startDelay;
}

void switchToNextFrequency() {
  testFrequencyIndex = (testFrequencyIndex + 1) % testFrequencyCount;
  currentFrequency = testFrequencies[testFrequencyIndex];
  Radio.Sleep();
  Radio.SetChannel(currentFrequency);
  // Fresh counters so each frequency's results are read on their own.
  sentCount = 0;
  receivedCount = 0;
  rxErrorCount = 0;
  lastReceived = "";
  noiseFloor = 0;
  noiseWindowMin = 0;
  noiseWindowStartMs = millis();
  Serial.printf("Switched to %lu Hz\n", (unsigned long)currentFrequency);
  state = STATE_RX;
  startRx();
  updateDisplay();
}

void loop() {
  // PRG button (GPIO0, active LOW): next test frequency, on press only.
  bool prgPressed = digitalRead(PRG_BUTTON_PIN) == LOW;
  if (prgPressed != prgWasPressed && millis() - prgLastChangeMs > 50) {
    prgWasPressed = prgPressed;
    prgLastChangeMs = millis();
    if (prgPressed && state == STATE_RX) switchToNextFrequency();
  }

  if (state == STATE_RX && millis() - lastTxMs > txIntervalMs) {
    Radio.Sleep();
    snprintf(txBuffer, BUFFER_SIZE, "AGAKBAY-TEST %s #%d", DEVICE_ID, sentCount + 1);
    Serial.print("Sending: ");
    Serial.println(txBuffer);
    Radio.Send((uint8_t *)txBuffer, strlen(txBuffer));
    state = STATE_TX;
    lastTxMs = millis();
  }

  // Sample the instantaneous RSSI while listening and keep the lowest value
  // over each 3 s window — the lowest reading is the background noise, not
  // a packet that happened to be on air during one sample.
  if (state == STATE_RX && millis() - lastNoiseSampleMs >= 100) {
    lastNoiseSampleMs = millis();
    int16_t sample = Radio.Rssi(MODEM_LORA);
    if (noiseWindowMin == 0 || sample < noiseWindowMin) noiseWindowMin = sample;
    if (millis() - noiseWindowStartMs >= 3000) {
      noiseFloor = noiseWindowMin;
      noiseWindowMin = 0;
      noiseWindowStartMs = millis();
      Serial.printf("Noise floor: %d dBm\n", noiseFloor);
      updateDisplay();
    }
  }

  Radio.IrqProcess();
}
