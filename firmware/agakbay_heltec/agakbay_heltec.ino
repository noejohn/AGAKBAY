#include <Arduino.h>
#include "HT_TinyGPS++.h"
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>
#include <Wire.h>
#include "HT_SSD1306Wire.h"
#include "LoRaWan_APP.h"
#include <Preferences.h>

// The V4 has an external LoRa front-end (power amplifier + receive LNA).
// Heltec's library only switches it on when a FEM type is chosen in
// Tools -> "LoRa FEM Type". The default (USE_NONE_PA) leaves the amplifier
// unpowered, which cripples range on both transmit and receive.
//   V4.2 boards: USE_GC1109_PA     V4.3 boards: USE_KCT8103L_PA
// For KCT8103L also set Tools -> "LoRa External FEM Receive Gain" = Enabled.
#if defined(WIFI_LORA_32_V4) && !defined(USE_GC1109_PA) && !defined(USE_KCT8103L_PA)
#error "Set Tools -> LoRa FEM Type to USE_GC1109_PA or USE_KCT8103L_PA (default leaves the V4 amplifier off = very short range)"
#endif

// GNSS wiring confirmed from the board's official GPSToUart example:
// VGNSS_CTRL enables power to the GNSS connector, Serial1 is the UART
// link to the L76K module (RX=33, TX=34).
#define VGNSS_CTRL 3
#define GNSS_RX_PIN 33
#define GNSS_TX_PIN 34
#define BUZZER_PIN 47

// External momentary SOS switch: wire between exposed GPIO4 and GND.
// The external latching power switch controls power; the onboard BOOT
// button remains untouched.
#define SOS_BUTTON_PIN 4
#define BATTERY_ADC_PIN 1
#define BATTERY_ADC_ENABLE_PIN 37

// Change this one line before flashing each board: "AGAKBAY-Hiker" for a
// hiker's unit, "AGAKBAY-TourGuide" for the tour guide's unit. The app
// scans for the name matching its own user's role, so each phone
// connects to the physically correct device instead of any nearby one.
#define DEVICE_NAME "AGAKBAY-TourGuide"

// These UUIDs must match lib/services/heltec_ble_service.dart exactly, or
// the app will never find the matching service/characteristics.
#define SERVICE_UUID "d64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0001"
#define LOCATION_CHAR_UUID "d64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0002"
#define SOS_CHAR_UUID "d64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0003"
#define HIKE_INFO_CHAR_UUID "d64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0004"
// New: notifies the phone when this board receives an SOS relayed over
// LoRa from another Heltec, so the guide's app can show it with no
// internet/cellular signal at all.
#define SOS_RELAY_CHAR_UUID "d64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0005"
// "I Can't Continue" — a hiker stopping partway through an active hike,
// not an emergency (that's SOS above), relayed the same way over LoRa so
// it still reaches the guide with zero signal.
#define STOP_CHAR_UUID "d64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0006"
#define STOP_RELAY_CHAR_UUID "d64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0007"
// The guide's acknowledgment travelling back the other way: the guide's
// phone writes "ACK|<hikerName>" here, it goes out over LoRa, and the
// hiker's board notifies its own phone through STOP_ACK_RELAY — so the
// hiker learns their guide saw the message even with zero signal.
#define STOP_ACK_CHAR_UUID "d64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0008"
#define STOP_ACK_RELAY_CHAR_UUID "d64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0009"
// The phone keeps this board up to date with "N|<name>" (its user's name)
// and "L|<lat>|<lng>" (its GPS), so a press of the physical SOS button goes
// out over LoRa at once with the real name and a location.
#define PHONE_INFO_CHAR_UUID "d64d4a5c-8ad6-4b71-9f1a-3e6c9f2b000a"
// Guide side: the phone writes "ALERT|<name>|<hasFix>|<lat>|<lng>|<reason>"
// for an SOS that reached it over the INTERNET, so this board beeps and
// shows it like a LoRa SOS. Never re-sent over LoRa.
#define SOS_ALERT_CHAR_UUID "d64d4a5c-8ad6-4b71-9f1a-3e6c9f2b000b"
// Notifies "BTN|<count>" to the phone when the physical SOS button is
// pressed, so the phone also sends that SOS over the internet.
#define SOS_BUTTON_CHAR_UUID "d64d4a5c-8ad6-4b71-9f1a-3e6c9f2b000c"
// Must match HeltecBleService.buttonSosReason in the app, so the internet
// and LoRa copies of a button SOS carry the same reason.
#define BUTTON_SOS_REASON "SOS button"
// The phone's GPS is only used for a button SOS while it's this fresh.
#define PHONE_LOCATION_MAX_AGE_MS 600000

// Confirmed working over the air in the standalone LoRa ping-pong test
// (firmware/agakbay_heltec_lora_test) — keep this in sync with whatever
// frequency that test actually used on both boards.
#define RF_FREQUENCY 915000000 // Hz
// SX1262 maximum. Only run this with the 915 MHz LoRa antenna attached —
// transmitting into no antenna can damage the radio.
#define TX_OUTPUT_POWER 22 // dBm
#define LORA_BANDWIDTH 0 // 0: 125 kHz
#define LORA_SPREADING_FACTOR 12
#define LORA_CODINGRATE 1 // 1: 4/5
#define LORA_PREAMBLE_LENGTH 8
#define LORA_SYMBOL_TIMEOUT 0
#define LORA_FIX_LENGTH_PAYLOAD_ON false
#define LORA_IQ_INVERSION_ON false
#define RX_TIMEOUT_VALUE 0
#define TX_TIMEOUT_VALUE 10000 // ms; allow long SF12 SOS packets to finish
#define LORA_BUFFER_SIZE 96

// One lost packet must not mean a lost SOS: every SOS goes out this many
// times, with a random gap between sends (so two hikers' repeats don't keep
// colliding). Receivers drop identical packets seen within
// DUPLICATE_WINDOW_MS, so the guide still gets one alert, not three.
#define SOS_SEND_COUNT 3
#define SOS_RETRY_GAP_MIN_MS 2000
#define SOS_RETRY_GAP_MAX_MS 4000
#define DUPLICATE_WINDOW_MS 60000

// Must be declared before the first function in this file: the Arduino IDE
// auto-generates function prototypes and inserts them above the first
// function, so a type used in a function signature (startBuzz) has to
// exist by then or compilation fails with "'BuzzPriority' has not been
// declared".
enum BuzzPriority { BUZZ_NONE = 0, BUZZ_INFO = 1, BUZZ_SOS = 2 };
// Which path an SOS reached this board by — see isCrossPathDuplicate().
enum SosSource { SOS_FROM_NONE, SOS_FROM_LORA, SOS_FROM_PHONE };

static SSD1306Wire display(0x3c, 500000, SDA_OLED, SCL_OLED, GEOMETRY_128_64, RST_OLED);

TinyGPSPlus gps;
BLECharacteristic *locationCharacteristic;
BLECharacteristic *sosRelayCharacteristic;
BLECharacteristic *stopRelayCharacteristic;
BLECharacteristic *stopAckRelayCharacteristic;
BLECharacteristic *sosButtonCharacteristic;
bool deviceConnected = false;
unsigned long lastNotifyMs = 0;
const unsigned long notifyIntervalMs = 5000;
unsigned long lastDisplayPageMs = 0;
const unsigned long displayPageIntervalMs = 3000;

int displayPage = 0;

// Set from the phone once it connects (see HikeInfoCallbacks) — empty
// until then, so the screen just shows placeholder "--" values.
// isGuideDevice picks which of the two layouts updateDisplay() draws:
// a hiker's phone sends "H|guideName|mountainName", a tour guide's phone
// sends "G|mountainName|participantCount".
bool isGuideDevice = false;
String hikeGuideName = "";
String hikeMountainName = "";
String hikeParticipantCount = "";

// --- LoRa relay state ---
// Every board runs the same firmware and can act as either the sender
// (SOS trigger) or the relay (receives a neighbor's SOS and forwards it
// to its own phone over BLE) — the two roles aren't hardcoded per board.
static RadioEvents_t RadioEvents;
enum RadioLinkState { RADIO_RX, RADIO_TX };
RadioLinkState radioState = RADIO_RX;
char loraTxBuffer[LORA_BUFFER_SIZE];
char loraRxBuffer[LORA_BUFFER_SIZE];

// Set by SosCallbacks::onWrite (BLE task) and consumed from loop() (Arduino
// task) rather than calling Radio.Send directly from the BLE callback —
// keeps every radio call on the one task that owns Radio.IrqProcess().
volatile bool sosPending = false;
String pendingSosName = "Hiker";
// The phone's own GPS supplies these — the onboard GNSS module is
// unreliable on the current hardware, so this board just relays the
// phone's coordinates over LoRa instead of measuring its own location.
double pendingSosLat = 0;
double pendingSosLng = 0;
// False only for a malformed/legacy write with no coordinates — the app
// itself refuses to call sendSos() without a real phone GPS fix, so this
// should be true in practice, but the firmware doesn't assume that.
bool pendingSosHasFix = false;
// "Lost", "Accident", "Others" or "Others: <note>" from the app's SOS
// reason picker — empty for a write from an older app build.
String pendingSosReason = "";

// The SOS currently being repeated (see SOS_SEND_COUNT).
char sosRepeatBuffer[LORA_BUFFER_SIZE];
int sosSendsRemaining = 0;
unsigned long nextSosSendMs = 0;

// Last packet handled, for dropping the repeats of the same SOS.
String lastHandledPacket = "";
unsigned long lastHandledPacketMs = 0;

String lastRelayHikerName = "";
String lastRelayReason = "";
bool lastRelayHasFix = false;
double lastRelayLat = 0;
double lastRelayLng = 0;
unsigned long sosBannerUntilMs = 0;
const unsigned long sosBannerDurationMs = 30000;
bool sosButtonWasPressed = false;
unsigned long sosButtonLastChangedMs = 0;
const unsigned long sosButtonDebounceMs = 40;
unsigned long sosButtonPressCount = 0;

// From the connected phone (see PhoneInfoCallbacks). Kept after the phone
// disconnects, so the button still sends the last known name and spot.
// Also saved to flash (see savePhoneInfoIfNeeded), so a restart or battery
// swap doesn't wipe them — the onboard GPS is broken, so without this a
// button SOS would go out as "Hiker" with no location.
String ownerName = "";
bool hasPhoneLocation = false;
double phoneLat = 0;
double phoneLng = 0;
unsigned long phoneLocationAtMs = 0;
// True only for a location received since boot (millis() restarts at 0, so
// a location loaded from flash has no meaningful age).
bool phoneLocationFromThisBoot = false;
Preferences phoneInfoStore;
volatile bool ownerNameDirty = false;
volatile bool phoneLocationDirty = false;
unsigned long phoneLocationSavedAtMs = 0;
// The phone sends a location every ~20 s; flash only needs it now and then.
const unsigned long phoneLocationSaveIntervalMs = 120000;

// --- Internet SOS forwarded by the guide's phone (see SosAlertCallbacks) ---
volatile bool alertPending = false;
String pendingAlertName = "";
String pendingAlertReason = "";
bool pendingAlertHasFix = false;
double pendingAlertLat = 0;
double pendingAlertLng = 0;

// The same SOS can reach this board twice: once over LoRa and once from the
// phone (it came over the internet too). The second copy is dropped. Each
// copy pairs with at most one copy from the other path, so a separate SOS
// from the same hiker later still alerts. (SosSource is declared near the
// top of the file, next to BuzzPriority, for the same reason.)
String lastSosAlertName = "";
SosSource lastSosAlertSource = SOS_FROM_NONE;
unsigned long lastSosAlertMs = 0;
#define CROSS_PATH_DUPLICATE_WINDOW_MS 120000

// --- "I Can't Continue" relay state ---
// Same send/receive plumbing as SOS above, kept as its own set of
// variables (rather than reusing the SOS ones) so a stop message can never
// be mistaken for, or overwrite, a real SOS in flight.
volatile bool stopPending = false;
String pendingStopName = "Hiker";
String pendingStopReason = "";

String lastRelayStopHikerName = "";
String lastRelayStopReason = "";
unsigned long stopBannerUntilMs = 0;
// Shorter than the SOS banner — this isn't an emergency, just a status
// update the guide should notice without it dominating the small screen.
const unsigned long stopBannerDurationMs = 15000;

// --- Guide acknowledgment of an ended hike (guide -> hiker) ---
volatile bool stopAckPending = false;
String pendingStopAckName = "";
String lastStopAckHikerName = "";
unsigned long stopAckBannerUntilMs = 0;
const unsigned long stopAckBannerDurationMs = 10000;

void VextOn() {
  pinMode(Vext, OUTPUT);
  digitalWrite(Vext, LOW);
}

// --- Non-blocking buzzer ---
// The buzzer used to run on delay(), and the 10 s SOS buzz blocked the
// whole loop with the radio asleep — the guide's board was deaf to any
// other LoRa packet (e.g. a second hiker's SOS) the entire time. Now a
// pattern is started here and stepped from loop() by updateBuzzer().
// (BuzzPriority itself is declared near the top of the file — see there.)
int buzzerPulsesLeft = 0;
unsigned long buzzerOnMs = 0;
unsigned long buzzerOffMs = 0;
bool buzzerIsOn = false;
unsigned long buzzerNextToggleMs = 0;
BuzzPriority buzzerPriority = BUZZ_NONE;

void startBuzz(int pulses, unsigned long onMs, unsigned long offMs,
               BuzzPriority priority) {
  // A gentle beep must never cut short a still-sounding SOS alarm.
  if (buzzerPulsesLeft > 0 && priority < buzzerPriority) return;
  buzzerPulsesLeft = pulses;
  buzzerOnMs = onMs;
  buzzerOffMs = offMs;
  buzzerPriority = priority;
  buzzerIsOn = true;
  digitalWrite(BUZZER_PIN, HIGH);
  buzzerNextToggleMs = millis() + onMs;
}

void updateBuzzer() {
  if (buzzerPulsesLeft <= 0 || (long)(millis() - buzzerNextToggleMs) < 0) {
    return;
  }
  if (buzzerIsOn) {
    digitalWrite(BUZZER_PIN, LOW);
    buzzerIsOn = false;
    buzzerPulsesLeft--;
    if (buzzerPulsesLeft <= 0) {
      buzzerPriority = BUZZ_NONE;
      return;
    }
    buzzerNextToggleMs = millis() + buzzerOffMs;
  } else {
    digitalWrite(BUZZER_PIN, HIGH);
    buzzerIsOn = true;
    buzzerNextToggleMs = millis() + buzzerOnMs;
  }
}

// Continuous buzzer for 10 seconds.
void buzzSOS() { startBuzz(1, 10000, 0, BUZZ_SOS); }

// Two short beeps — deliberately much gentler than buzzSOS(), since this
// fires for "a hiker stopped, not an emergency," not a real SOS. The guide
// should notice it, not be startled by it.
void buzzStop() { startBuzz(2, 200, 150, BUZZ_INFO); }

// Heltec WiFi LoRa 32 V3 battery sense uses GPIO1 through a 390k/100k
// divider, enabled by driving GPIO37 high. This percentage is an estimate
// for a single-cell Li-ion battery (about 3.3V empty to 4.2V full).
int readBatteryPercent() {
  uint32_t millivolts = 0;
  for (int i = 0; i < 8; i++) {
    millivolts += analogReadMilliVolts(BATTERY_ADC_PIN) * 4.9f;
    delay(2);
  }
  millivolts /= 8;
  if (millivolts <= 3300) return 0;
  if (millivolts >= 4200) return 100;
  return (millivolts - 3300) * 100 / 900;
}

void drawBatteryPercent() {
  const int batteryPercent = readBatteryPercent();

  // Compact phone-style battery icon: outline, terminal, and a fill level
  // tied to the measured percentage.
  const int iconX = 87;
  const int iconY = 1;
  const int iconWidth = 14;
  const int iconHeight = 8;
  const int innerWidth = iconWidth - 4;
  const int fillWidth = innerWidth * batteryPercent / 100;

  display.drawRect(iconX, iconY, iconWidth, iconHeight);
  display.fillRect(iconX + iconWidth, iconY + 2, 2, 4);
  if (fillWidth > 0) {
    display.fillRect(iconX + 2, iconY + 2, fillWidth, iconHeight - 4);
  }

  display.setTextAlignment(TEXT_ALIGN_RIGHT);
  display.drawString(128, 0, String(batteryPercent) + "%");
  display.setTextAlignment(TEXT_ALIGN_LEFT);
}

// A press of the physical SOS button: goes out over LoRa right away, and
// the connected phone (if any) is told so it also sends it over the
// internet. Name and location come from the phone's last update, since the
// onboard GPS module is unreliable; the onboard GPS is only a fallback.
void queueButtonSos() {
  if (sosPending) return;
  pendingSosName = ownerName.length() > 0 ? ownerName : String("Hiker");
  bool phoneLocationFresh =
      hasPhoneLocation && phoneLocationFromThisBoot &&
      millis() - phoneLocationAtMs < PHONE_LOCATION_MAX_AGE_MS;
  if (phoneLocationFresh) {
    pendingSosHasFix = true;
    pendingSosLat = phoneLat;
    pendingSosLng = phoneLng;
  } else if (gps.location.isValid()) {
    pendingSosHasFix = true;
    pendingSosLat = gps.location.lat();
    pendingSosLng = gps.location.lng();
  } else if (hasPhoneLocation) {
    // Older (or from before a restart), but in an emergency the last known
    // spot is far better than none.
    pendingSosHasFix = true;
    pendingSosLat = phoneLat;
    pendingSosLng = phoneLng;
  } else {
    pendingSosHasFix = false;
    pendingSosLat = 0;
    pendingSosLng = 0;
  }
  pendingSosReason = BUTTON_SOS_REASON;
  sosPending = true;
  Serial.printf("SOS triggered by button: %s, fix=%s at %.6f,%.6f\n",
                pendingSosName.c_str(), pendingSosHasFix ? "yes" : "NO",
                pendingSosLat, pendingSosLng);

  if (deviceConnected) {
    sosButtonPressCount++;
    String payload = "BTN|" + String(sosButtonPressCount);
    sosButtonCharacteristic->setValue((uint8_t *)payload.c_str(), payload.length());
    sosButtonCharacteristic->notify();
  }

  // Brief feedback that works even when no phone is connected.
  startBuzz(3, 100, 100, BUZZ_INFO);
}

// True when this SOS is the second copy of one that already alerted by the
// other path (LoRa vs. the phone's internet copy) — see lastSosAlertName.
bool isCrossPathDuplicate(const String &name, SosSource source) {
  bool duplicate = lastSosAlertSource != SOS_FROM_NONE &&
                   lastSosAlertSource != source &&
                   lastSosAlertName.equalsIgnoreCase(name) &&
                   millis() - lastSosAlertMs < CROSS_PATH_DUPLICATE_WINDOW_MS;
  if (duplicate) {
    // Paired up: a third copy (a new SOS) alerts again.
    lastSosAlertSource = SOS_FROM_NONE;
    lastSosAlertName = "";
    return true;
  }
  lastSosAlertName = name;
  lastSosAlertSource = source;
  lastSosAlertMs = millis();
  return false;
}

// Shows an SOS the guide's phone received over the internet: same banner
// and buzz as a LoRa SOS, but not forwarded back to the phone (it came from
// there) and not sent out over LoRa.
void showPhoneSosAlert() {
  String name = pendingAlertName;
  name.trim();
  if (isCrossPathDuplicate(name, SOS_FROM_PHONE)) {
    Serial.printf("Internet SOS from %s already shown via LoRa - ignored.\n",
                  name.c_str());
    return;
  }
  lastRelayHikerName = name;
  lastRelayReason = pendingAlertReason;
  lastRelayHasFix = pendingAlertHasFix;
  lastRelayLat = pendingAlertLat;
  lastRelayLng = pendingAlertLng;
  sosBannerUntilMs = millis() + sosBannerDurationMs;
  updateDisplay();
  Serial.printf("SOS alert from phone: %s (%s)\n", name.c_str(),
                pendingAlertReason.c_str());
  buzzSOS();
}

// Redraws the whole screen from current state. Called on every state change
// (BLE connect/disconnect, hike info received, GPS fix acquired) rather than
// on a timer — the status only needs to change when something actually
// changed, and redrawing constantly would just flicker for no reason.
void updateDisplay() {
  display.clear();
  display.setTextAlignment(TEXT_ALIGN_LEFT);
  display.setFont(ArialMT_Plain_10);
  drawBatteryPercent();

  // A relayed SOS takes over the whole screen for a while.
  // Five single lines (rather than wrapping ones) so the reason fits
  // alongside name and location on the 64px-tall screen.
  if (sosBannerUntilMs != 0 && millis() < sosBannerUntilMs) {
    display.drawString(0, 0, "!!! SOS RECEIVED !!!");

    display.drawString(0, 13, "From: " + lastRelayHikerName);

    display.drawString(
        0, 26,
        "Reason: " + (lastRelayReason.length() > 0 ? lastRelayReason : String("--")));

    display.drawString(
        0, 39,
        lastRelayHasFix
            ? String(lastRelayLat, 5) + "," + String(lastRelayLng, 5)
            : "Location: no GPS fix yet");

    display.drawString(0, 52, "Check the app");

    display.display();
    return;
  }

  // A relayed "can't continue" banner — only shown once there's no active
  // SOS banner, since a real emergency always takes priority over this.
  if (stopBannerUntilMs != 0 && millis() < stopBannerUntilMs) {
    display.drawString(0, 0, "Hiker Ended Hike");

    display.drawStringMaxWidth(
        0, 16, 128,
        "From: " + lastRelayStopHikerName);

    display.drawStringMaxWidth(
        0, 34, 128,
        lastRelayStopReason.length() > 0 ? lastRelayStopReason : "(no reason given)");

    display.drawString(0, 54, "via LoRa - no signal");

    display.display();
    return;
  }

  // The guide's acknowledgment arriving back on a hiker's board.
  if (stopAckBannerUntilMs != 0 && millis() < stopAckBannerUntilMs) {
    display.drawString(0, 0, "Guide acknowledged");

    display.drawStringMaxWidth(
        0, 16, 128,
        "Your guide saw that " + lastStopAckHikerName + " ended the hike.");

    display.drawString(0, 54, "via LoRa - no signal");

    display.display();
    return;
  }

  // Common status information
  display.drawString(
      0, 0,
      deviceConnected ? "BLE: Connected" : "BLE: Adv.");

  display.drawString(
      0, 12,
      gps.location.isValid() ? "GPS: Locked" : "GPS: Waiting...");

  // Automatically cycle through the details.
  if (isGuideDevice) {
    if (displayPage == 0) {
      // Page 1: Mountain
      display.drawString(0, 28, "Mountain:");

      display.drawStringMaxWidth(
          0,
          44,
          128,
          hikeMountainName.length() > 0
              ? hikeMountainName
              : "--");

    } else {
      // Page 2: Hikers
      display.drawString(0, 28, "Hikers:");

      display.drawStringMaxWidth(
          0,
          44,
          128,
          hikeParticipantCount.length() > 0
              ? hikeParticipantCount + " Participants"
              : "--");
    }
  } else {
    if (displayPage == 0) {
      // Page 1: Guide
      display.drawString(0, 28, "Guide:");

      display.drawStringMaxWidth(
          0,
          44,
          128,
          hikeGuideName.length() > 0
              ? hikeGuideName
              : "--");

    } else {
      // Page 2: Mountain
      display.drawString(0, 28, "Mountain:");

      display.drawStringMaxWidth(
          0,
          44,
          128,
          hikeMountainName.length() > 0
              ? hikeMountainName
              : "--");
    }
  }

  display.display();
}

class ServerCallbacks : public BLEServerCallbacks {
  void onConnect(BLEServer *server) override {
    deviceConnected = true;
    updateDisplay();
  }

  void onDisconnect(BLEServer *server) override {
    deviceConnected = false;
    hikeGuideName = "";
    hikeMountainName = "";
    hikeParticipantCount = "";
    updateDisplay();
    // A connected central stops advertising automatically, so it has to be
    // restarted here or the phone can never reconnect after a drop.
    server->getAdvertising()->start();
  }
};

class SosCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *characteristic) override {
    // Phone writes "SOS|<hikerName>|<lat>|<lng>|<reason>" — coordinates
    // come from the PHONE's own GPS now, not this board's (unreliable)
    // onboard GNSS module. reason is last and optional (older app builds
    // don't send it), and may itself contain '|', so it's everything after
    // the fourth separator. Falls back to "Hiker"/0,0 for any
    // malformed/older write so a bad parse never silently drops the SOS
    // trigger itself.
    String value = String(characteristic->getValue().c_str());
    String hikerName = "Hiker";
    double lat = 0;
    double lng = 0;
    bool hasFix = false;
    String reason = "";
    int p1 = value.indexOf('|');
    if (p1 != -1) {
      int p2 = value.indexOf('|', p1 + 1);
      int p3 = p2 == -1 ? -1 : value.indexOf('|', p2 + 1);
      if (p2 != -1 && p3 != -1) {
        int p4 = value.indexOf('|', p3 + 1);
        hikerName = value.substring(p1 + 1, p2);
        lat = value.substring(p2 + 1, p3).toDouble();
        lng = (p4 == -1 ? value.substring(p3 + 1) : value.substring(p3 + 1, p4))
                  .toDouble();
        if (p4 != -1) reason = value.substring(p4 + 1);
        hasFix = true;
      } else if (p1 + 1 < (int)value.length()) {
        hikerName = value.substring(p1 + 1);
      }
    }
    Serial.printf("SOS triggered from phone app: %s at %.6f,%.6f (fix=%s, reason=%s)\n",
                  hikerName.c_str(), lat, lng, hasFix ? "yes" : "NO",
                  reason.c_str());
    pendingSosName = hikerName;
    pendingSosLat = lat;
    pendingSosLng = lng;
    pendingSosHasFix = hasFix;
    pendingSosReason = reason;
    sosPending = true;

    // Remember this fresh location too, for a later press of the button.
    if (hasFix && !(lat == 0 && lng == 0)) {
      phoneLat = lat;
      phoneLng = lng;
      phoneLocationAtMs = millis();
      phoneLocationFromThisBoot = true;
      hasPhoneLocation = true;
      phoneLocationDirty = true;
    }
  }
};

class StopCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *characteristic) override {
    // Phone writes "STOP|<hikerName>|<reason>" — reason is free text and
    // may itself contain '|', so it's taken as everything after the
    // second separator rather than split any further.
    String value = String(characteristic->getValue().c_str());
    String hikerName = "Hiker";
    String reason = "";
    int p1 = value.indexOf('|');
    if (p1 != -1) {
      int p2 = value.indexOf('|', p1 + 1);
      if (p2 != -1) {
        hikerName = value.substring(p1 + 1, p2);
        reason = value.substring(p2 + 1);
      } else if (p1 + 1 < (int)value.length()) {
        hikerName = value.substring(p1 + 1);
      }
    }
    Serial.printf("Stop-hiking triggered from phone app: %s (%s)\n",
                  hikerName.c_str(), reason.c_str());
    pendingStopName = hikerName;
    pendingStopReason = reason;
    stopPending = true;
  }
};

class StopAckCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *characteristic) override {
    // Guide's phone writes "ACK|<hikerName>" after tapping Acknowledge.
    String value = String(characteristic->getValue().c_str());
    int p1 = value.indexOf('|');
    if (p1 == -1 || p1 + 1 >= (int)value.length()) return;
    pendingStopAckName = value.substring(p1 + 1);
    Serial.printf("Stop acknowledgment from phone app for: %s\n",
                  pendingStopAckName.c_str());
    stopAckPending = true;
  }
};

class PhoneInfoCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *characteristic) override {
    // "N|<name>" or "L|<lat>|<lng>" — see PHONE_INFO_CHAR_UUID.
    String value = String(characteristic->getValue().c_str());
    if (value.startsWith("N|")) {
      String name = value.substring(2);
      name.trim();
      if (name.length() == 0) return;
      if (name != ownerName) ownerNameDirty = true;
      ownerName = name;
      Serial.printf("Owner name from phone: %s\n", ownerName.c_str());
    } else if (value.startsWith("L|")) {
      int sep = value.indexOf('|', 2);
      if (sep == -1) return;
      double lat = value.substring(2, sep).toDouble();
      double lng = value.substring(sep + 1).toDouble();
      // toDouble() gives 0 for garbage; 0,0 is never a real hiking spot.
      if (lat == 0 && lng == 0) return;
      phoneLat = lat;
      phoneLng = lng;
      phoneLocationAtMs = millis();
      phoneLocationFromThisBoot = true;
      hasPhoneLocation = true;
      phoneLocationDirty = true;
    }
  }
};

class SosAlertCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *characteristic) override {
    // "ALERT|<name>|<hasFix 0/1>|<lat>|<lng>|<reason>" — reason may itself
    // contain '|', so it's everything after the fifth separator. Shown from
    // loop() (see showPhoneSosAlert), not from this BLE task.
    String value = String(characteristic->getValue().c_str());
    if (!value.startsWith("ALERT|")) return;
    int p1 = value.indexOf('|', 6);
    int p2 = p1 == -1 ? -1 : value.indexOf('|', p1 + 1);
    int p3 = p2 == -1 ? -1 : value.indexOf('|', p2 + 1);
    int p4 = p3 == -1 ? -1 : value.indexOf('|', p3 + 1);
    if (p4 == -1) return;
    pendingAlertName = value.substring(6, p1);
    pendingAlertHasFix = value.substring(p1 + 1, p2) == "1";
    pendingAlertLat = value.substring(p2 + 1, p3).toDouble();
    pendingAlertLng = value.substring(p3 + 1, p4).toDouble();
    pendingAlertReason = value.substring(p4 + 1);
    alertPending = true;
  }
};



// --- LoRa radio callbacks ---
// Half-duplex on a single antenna: the state machine below alternates
// between listening (RADIO_RX, the normal resting state) and a brief
// transmit window only when an SOS is actually pending.

// Every return to listening goes through here. Heltec's library drives the
// V4's GC1109 front-end into transmit mode (PA_TX_EN, GPIO46, HIGH) in
// RadioSend() but never drives it back LOW for receive — so after a board
// had sent even one packet, it kept listening through the PA's transmit
// path with the receive LNA bypassed, badly hurting receive range.
#define GC1109_PA_TX_EN_PIN 46
void startLoraRx() {
#if defined(USE_GC1109_PA)
  pinMode(GC1109_PA_TX_EN_PIN, OUTPUT);
  digitalWrite(GC1109_PA_TX_EN_PIN, LOW);
#endif
  Radio.Rx(RX_TIMEOUT_VALUE);
}

// The next SOS repeat waits a random gap counted from when this send
// finished, so two boards repeating at once drift apart instead of
// colliding on every attempt.
void scheduleNextSosRepeat() {
  if (sosSendsRemaining > 0) {
    nextSosSendMs =
        millis() + random(SOS_RETRY_GAP_MIN_MS, SOS_RETRY_GAP_MAX_MS + 1);
  }
}

void onLoraTxDone() {
  Serial.println("LoRa: packet sent.");
  scheduleNextSosRepeat();
  radioState = RADIO_RX;
  startLoraRx();
}

void onLoraTxTimeout() {
  // Counts as one of the SOS_SEND_COUNT attempts; the remaining repeats
  // still go out.
  Serial.println("LoRa: send timed out.");
  Radio.Sleep();
  scheduleNextSosRepeat();
  radioState = RADIO_RX;
  startLoraRx();
}

// Wire format from a neighbor board:
// "SOS|<hikerName>|<hasFix 0/1>|<lat>|<lng>|<reason>" — reason is missing
// entirely from older firmware, and may itself contain '|'.
// hasFix matters: a board with no GPS lock yet (common right after power-on,
// or indoors) would otherwise send 0.0,0.0 — a real spot in the ocean — and
// the guide could mistake that for the hiker's actual position.
void handleReceivedLoraSosPacket(const String &packet, int16_t rssi) {
  int p1 = packet.indexOf('|', 4);
  int p2 = p1 == -1 ? -1 : packet.indexOf('|', p1 + 1);
  int p3 = p2 == -1 ? -1 : packet.indexOf('|', p2 + 1);
  if (p1 == -1 || p2 == -1 || p3 == -1) return;
  int p4 = packet.indexOf('|', p3 + 1);

  String senderName = packet.substring(4, p1);
  senderName.trim();
  if (isCrossPathDuplicate(senderName, SOS_FROM_LORA)) {
    Serial.printf("LoRa: SOS from %s already shown via the internet - ignored (RSSI %d)\n",
                  senderName.c_str(), rssi);
    return;
  }

  lastRelayHikerName = packet.substring(4, p1);
  String fixStr = packet.substring(p1 + 1, p2);
  String latStr = packet.substring(p2 + 1, p3);
  String lngStr = p4 == -1 ? packet.substring(p3 + 1) : packet.substring(p3 + 1, p4);
  lastRelayReason = p4 == -1 ? "" : packet.substring(p4 + 1);
  bool hasFix = fixStr == "1";
  lastRelayHasFix = hasFix;
  lastRelayLat = latStr.toDouble();
  lastRelayLng = lngStr.toDouble();
  sosBannerUntilMs = millis() + sosBannerDurationMs;

  // Draw the banner BEFORE the 10-second buzzer blocks this task, so the
  // guide can already read who and why while it's still sounding.
  updateDisplay();

  Serial.printf("LoRa: SOS received from %s (%s), fix=%s, at %s,%s (RSSI %d)\n",
                lastRelayHikerName.c_str(), lastRelayReason.c_str(),
                hasFix ? "yes" : "NO", latStr.c_str(), lngStr.c_str(), rssi);

  // Forward to this board's own connected phone —
  // "hikerName|hasFix|lat|lng|reason". Also sent before the buzzer so the
  // guide's app shows it immediately.
  String relayPayload = lastRelayHikerName + "|" + fixStr + "|" + latStr + "|" +
                        lngStr + "|" + lastRelayReason;
  sosRelayCharacteristic->setValue((uint8_t *)relayPayload.c_str(), relayPayload.length());
  sosRelayCharacteristic->notify();

  buzzSOS();
}

// Wire format from a neighbor board: "STOP|<hikerName>|<reason>". reason is
// free text and may itself contain '|', so everything after the hiker
// name's separator is taken as-is rather than split any further.
void handleReceivedLoraStopPacket(const String &packet, int16_t rssi) {
  int p1 = packet.indexOf('|', 5);
  if (p1 == -1) return;

  lastRelayStopHikerName = packet.substring(5, p1);
  lastRelayStopReason = packet.substring(p1 + 1);
  stopBannerUntilMs = millis() + stopBannerDurationMs;

  buzzStop();

  Serial.printf("LoRa: stop-hiking received from %s: %s (RSSI %d)\n",
                lastRelayStopHikerName.c_str(), lastRelayStopReason.c_str(), rssi);

  // Forward to this board's own connected phone — "hikerName|reason".
  String relayPayload = lastRelayStopHikerName + "|" + lastRelayStopReason;
  stopRelayCharacteristic->setValue((uint8_t *)relayPayload.c_str(), relayPayload.length());
  stopRelayCharacteristic->notify();

  updateDisplay();
}

// Wire format from the guide's board: "ACK|<hikerName>". Every board in
// range hears it; each phone decides whether the name is its own hiker.
void handleReceivedLoraAckPacket(const String &packet, int16_t rssi) {
  if (packet.length() <= 4) return;
  lastStopAckHikerName = packet.substring(4);
  stopAckBannerUntilMs = millis() + stopAckBannerDurationMs;

  Serial.printf("LoRa: guide acknowledged %s (RSSI %d)\n",
                lastStopAckHikerName.c_str(), rssi);

  // Forward to this board's own connected phone — just "hikerName".
  stopAckRelayCharacteristic->setValue(
      (uint8_t *)lastStopAckHikerName.c_str(), lastStopAckHikerName.length());
  stopAckRelayCharacteristic->notify();

  updateDisplay();

  // One short, gentle beep — this is reassurance, not an alert.
  startBuzz(1, 150, 0, BUZZ_INFO);
}

void handleReceivedLoraPacket(const String &packet, int16_t rssi) {
  // Each SOS arrives up to SOS_SEND_COUNT times; act on the first copy
  // only, so the guide gets one alert/notification rather than three.
  if (packet == lastHandledPacket &&
      millis() - lastHandledPacketMs < DUPLICATE_WINDOW_MS) {
    Serial.printf("LoRa: duplicate ignored (RSSI %d)\n", rssi);
    return;
  }
  lastHandledPacket = packet;
  lastHandledPacketMs = millis();

  if (packet.startsWith("SOS|")) {
    handleReceivedLoraSosPacket(packet, rssi);
  } else if (packet.startsWith("STOP|")) {
    handleReceivedLoraStopPacket(packet, rssi);
  } else if (packet.startsWith("ACK|")) {
    handleReceivedLoraAckPacket(packet, rssi);
  }
}

void onLoraRxDone(uint8_t *payload, uint16_t size, int16_t rssi, int8_t snr) {
  Radio.Sleep();
  uint16_t len = size < LORA_BUFFER_SIZE - 1 ? size : LORA_BUFFER_SIZE - 1;
  memcpy(loraRxBuffer, payload, len);
  loraRxBuffer[len] = '\0';
  handleReceivedLoraPacket(String(loraRxBuffer), rssi);
  radioState = RADIO_RX;
  startLoraRx();
}

void onLoraRxTimeout() {
  radioState = RADIO_RX;
  startLoraRx();
}

void onLoraRxError() {
  radioState = RADIO_RX;
  startLoraRx();
}

// Phone writes "H|guideName|mountainName" (hiker) or "G|mountainName|
// participantCount" (tour guide) once connected, so the device can show
// hike context even if no one is looking at the app.
class HikeInfoCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *characteristic) override {
    String value = characteristic->getValue().c_str();
    int firstSep = value.indexOf('|');
    if (firstSep == -1) {
      return;
    }
    String mode = value.substring(0, firstSep);
    String rest = value.substring(firstSep + 1);
    int secondSep = rest.indexOf('|');
    if (secondSep == -1) {
      return;
    }

    if (mode == "G") {
      isGuideDevice = true;
      hikeMountainName = rest.substring(0, secondSep);
      hikeParticipantCount = rest.substring(secondSep + 1);
    } else {
      isGuideDevice = false;
      hikeGuideName = rest.substring(0, secondSep);
      hikeMountainName = rest.substring(secondSep + 1);
    }
    updateDisplay();
  }
};

void setupGnss() {
  pinMode(VGNSS_CTRL, OUTPUT);
  digitalWrite(VGNSS_CTRL, HIGH);
  // Confirmed against Heltec's own official GPS_test() example: this
  // board's L76K module talks at 115200, not the 9600 some L76K modules
  // default to elsewhere — an earlier guess of 9600 here was wrong.
  Serial1.begin(115200, SERIAL_8N1, GNSS_RX_PIN, GNSS_TX_PIN);
}

void setupDisplay() {
  VextOn();
  delay(100);
  display.init();
  display.setFont(ArialMT_Plain_10);
}

void setupBle() {
  BLEDevice::init(DEVICE_NAME);
  BLEServer *server = BLEDevice::createServer();
  server->setCallbacks(new ServerCallbacks());

  // The default of 15 handles is too few for 12 characteristics (each takes
  // 2, or 3 with a notify descriptor) — past it, characteristics silently
  // fail to appear and the app never finds them.
  BLEService *service = server->createService(BLEUUID(SERVICE_UUID), 48);

  locationCharacteristic = service->createCharacteristic(
      LOCATION_CHAR_UUID,
      BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
  locationCharacteristic->addDescriptor(new BLE2902());

  BLECharacteristic *sosCharacteristic = service->createCharacteristic(
      SOS_CHAR_UUID, BLECharacteristic::PROPERTY_WRITE);
  sosCharacteristic->setCallbacks(new SosCallbacks());

  BLECharacteristic *hikeInfoCharacteristic = service->createCharacteristic(
      HIKE_INFO_CHAR_UUID, BLECharacteristic::PROPERTY_WRITE);
  hikeInfoCharacteristic->setCallbacks(new HikeInfoCallbacks());

  sosRelayCharacteristic = service->createCharacteristic(
      SOS_RELAY_CHAR_UUID,
      BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
  sosRelayCharacteristic->addDescriptor(new BLE2902());

  BLECharacteristic *stopCharacteristic = service->createCharacteristic(
      STOP_CHAR_UUID, BLECharacteristic::PROPERTY_WRITE);
  stopCharacteristic->setCallbacks(new StopCallbacks());

  stopRelayCharacteristic = service->createCharacteristic(
      STOP_RELAY_CHAR_UUID,
      BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
  stopRelayCharacteristic->addDescriptor(new BLE2902());

  BLECharacteristic *stopAckCharacteristic = service->createCharacteristic(
      STOP_ACK_CHAR_UUID, BLECharacteristic::PROPERTY_WRITE);
  stopAckCharacteristic->setCallbacks(new StopAckCallbacks());

  stopAckRelayCharacteristic = service->createCharacteristic(
      STOP_ACK_RELAY_CHAR_UUID,
      BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
  stopAckRelayCharacteristic->addDescriptor(new BLE2902());

  BLECharacteristic *phoneInfoCharacteristic = service->createCharacteristic(
      PHONE_INFO_CHAR_UUID, BLECharacteristic::PROPERTY_WRITE);
  phoneInfoCharacteristic->setCallbacks(new PhoneInfoCallbacks());

  BLECharacteristic *sosAlertCharacteristic = service->createCharacteristic(
      SOS_ALERT_CHAR_UUID, BLECharacteristic::PROPERTY_WRITE);
  sosAlertCharacteristic->setCallbacks(new SosAlertCallbacks());

  sosButtonCharacteristic = service->createCharacteristic(
      SOS_BUTTON_CHAR_UUID,
      BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
  sosButtonCharacteristic->addDescriptor(new BLE2902());

  service->start();

  BLEAdvertising *advertising = BLEDevice::getAdvertising();
  advertising->addServiceUUID(SERVICE_UUID);
  advertising->setScanResponse(true);
  BLEDevice::startAdvertising();
}

void setupLora() {
  Mcu.begin(HELTEC_BOARD, SLOW_CLK_TPYE);

  RadioEvents.TxDone = onLoraTxDone;
  RadioEvents.TxTimeout = onLoraTxTimeout;
  RadioEvents.RxDone = onLoraRxDone;
  RadioEvents.RxTimeout = onLoraRxTimeout;
  RadioEvents.RxError = onLoraRxError;

  Radio.Init(&RadioEvents);
  Radio.SetChannel(RF_FREQUENCY);
  Radio.SetTxConfig(MODEM_LORA, TX_OUTPUT_POWER, 0, LORA_BANDWIDTH,
                     LORA_SPREADING_FACTOR, LORA_CODINGRATE,
                     LORA_PREAMBLE_LENGTH, LORA_FIX_LENGTH_PAYLOAD_ON,
                     true, 0, 0, LORA_IQ_INVERSION_ON, TX_TIMEOUT_VALUE);
  Radio.SetRxConfig(MODEM_LORA, LORA_BANDWIDTH, LORA_SPREADING_FACTOR,
                     LORA_CODINGRATE, 0, LORA_PREAMBLE_LENGTH,
                     LORA_SYMBOL_TIMEOUT, LORA_FIX_LENGTH_PAYLOAD_ON,
                     0, true, 0, 0, LORA_IQ_INVERSION_ON, true);

  radioState = RADIO_RX;
  startLoraRx();
}

// The last name/location the phone sent, so they survive a restart.
void loadPhoneInfo() {
  phoneInfoStore.begin("phoneinfo", true);
  ownerName = phoneInfoStore.getString("name", "");
  hasPhoneLocation = phoneInfoStore.getBool("hasLoc", false);
  phoneLat = phoneInfoStore.getDouble("lat", 0);
  phoneLng = phoneInfoStore.getDouble("lng", 0);
  phoneInfoStore.end();
  Serial.printf("[boot] Saved phone info: name=%s, location=%s %.6f,%.6f\n",
                ownerName.length() > 0 ? ownerName.c_str() : "(none)",
                hasPhoneLocation ? "yes" : "no", phoneLat, phoneLng);
}

// Called from loop(), not the BLE callback, so flash writes never stall BLE.
// The name is saved at once; the location at most every couple of minutes.
void savePhoneInfoIfNeeded() {
  bool saveName = ownerNameDirty;
  bool saveLocation =
      phoneLocationDirty &&
      (phoneLocationSavedAtMs == 0 ||
       millis() - phoneLocationSavedAtMs >= phoneLocationSaveIntervalMs);
  if (!saveName && !saveLocation) return;

  phoneInfoStore.begin("phoneinfo", false);
  if (saveName) {
    ownerNameDirty = false;
    phoneInfoStore.putString("name", ownerName);
  }
  if (saveLocation) {
    phoneLocationDirty = false;
    phoneLocationSavedAtMs = millis();
    phoneInfoStore.putBool("hasLoc", true);
    phoneInfoStore.putDouble("lat", phoneLat);
    phoneInfoStore.putDouble("lng", phoneLng);
  }
  phoneInfoStore.end();
}

void setup() {
  Serial.begin(115200);
  delay(500);
  analogReadResolution(12);
  pinMode(BATTERY_ADC_ENABLE_PIN, OUTPUT);
  digitalWrite(BATTERY_ADC_ENABLE_PIN, HIGH);
  pinMode(SOS_BUTTON_PIN, INPUT_PULLUP);

  pinMode(BUZZER_PIN, OUTPUT);
  digitalWrite(BUZZER_PIN, LOW);
  // Temporary checkpoint prints — whichever line prints LAST before the
  // Monitor goes silent tells us exactly which setup step is hanging.
  // Safe to delete once boot completes reliably.
  Serial.println("[boot] Serial ready");
  setupDisplay();
  Serial.println("[boot] Display ready");
  setupGnss();
  Serial.println("[boot] GNSS ready");
  // Before BLE starts, so a phone write can't race the values from flash.
  loadPhoneInfo();
  setupBle();
  Serial.println("[boot] BLE ready");
  setupLora();
  Serial.println("[boot] LoRa ready");

  // Range diagnostic: shows which LoRa front-end this firmware was built
  // with, so a board flashed with the wrong Tools -> "LoRa FEM Type" is
  // obvious at a glance instead of only showing up as short range.
#if defined(USE_GC1109_PA)
  const char *femType = "FEM: GC1109";
#elif defined(USE_KCT8103L_PA)
  const char *femType = "FEM: KCT8103L";
#else
  const char *femType = "FEM: NONE (bad!)";
#endif
  Serial.printf("[boot] %s, %d MHz, SF%d, %d dBm\n", femType,
                (int)(RF_FREQUENCY / 1000000), LORA_SPREADING_FACTOR,
                TX_OUTPUT_POWER);
  display.clear();
  display.setFont(ArialMT_Plain_10);
  display.drawString(0, 0, "AGAKBAY LoRa");
  display.drawString(0, 16, femType);
  display.drawString(0, 32, String(RF_FREQUENCY / 1000000) + " MHz  SF" +
                                String(LORA_SPREADING_FACTOR));
  display.drawString(0, 48, String(TX_OUTPUT_POWER) + " dBm");
  display.display();
  delay(3000);

  updateDisplay();
  Serial.println("AGAKBAY Heltec ready, advertising as " DEVICE_NAME);
}

void loop() {
  savePhoneInfoIfNeeded();

  // Debounce the external SOS button and trigger once on its press edge.
  bool buttonPressed = digitalRead(SOS_BUTTON_PIN) == LOW;
  if (buttonPressed != sosButtonWasPressed) {
    if (millis() - sosButtonLastChangedMs >= sosButtonDebounceMs) {
      sosButtonWasPressed = buttonPressed;
      sosButtonLastChangedMs = millis();
      if (buttonPressed) queueButtonSos();
    }
  } else {
    sosButtonLastChangedMs = millis();
  }

  // Temporary debug aid: mirrors raw GPS module output to the Serial
  // Monitor. Readable text starting with "$" (e.g. "$GNRMC,...") means
  // the module is talking and the baud rate is right — TinyGPS++ just
  // hasn't gotten a satellite lock yet, so wait it out under open sky.
  // Garbage/binary-looking characters mean the baud rate or wiring is
  // still wrong. Safe to delete once you've confirmed a fix.
  while (Serial1.available() > 0) {
    char c = Serial1.read();
    Serial.write(c);
    gps.encode(c);
  }

  if (millis() - lastNotifyMs > notifyIntervalMs) {
    if (gps.location.isValid()) {
      if (deviceConnected) {
        char payload[32];
        snprintf(payload, sizeof(payload), "%.6f,%.6f", gps.location.lat(),
                  gps.location.lng());
        locationCharacteristic->setValue((uint8_t *)payload, strlen(payload));
        locationCharacteristic->notify();
        Serial.println(payload);
      }
    }
    updateDisplay();
    lastNotifyMs = millis();
  }

  if (millis() - lastDisplayPageMs >= displayPageIntervalMs) {
    displayPage = (displayPage + 1) % 2;
    updateDisplay();
    lastDisplayPageMs = millis();
  }

  // Send is deferred to here (rather than done inside SosCallbacks::onWrite)
  // so every Radio.* call happens on this one task, alongside IrqProcess.
  if (sosPending && radioState == RADIO_RX) {
    sosPending = false;
    // Coordinates come from the triggering phone's own GPS (see
    // SosCallbacks::onWrite) — this board's onboard GNSS module is
    // unreliable on the current hardware, so it's not used here at all.
    // hasFix is sent explicitly (0/1) rather than inferred from 0.0,0.0 on
    // the receiving end — a real GPS fix at exactly null island is
    // astronomically unlikely, but "0.0,0.0 means no fix" is still a
    // fragile assumption to bake into the receiver.
    // reason goes last so snprintf's truncation (if name + reason are ever
    // too long for loraTxBuffer) can only clip the reason, never the
    // coordinates.
    // Built once into sosRepeatBuffer and sent SOS_SEND_COUNT times by the
    // branch below — byte-identical copies, which is what lets receivers
    // recognise and drop the repeats. A newer SOS replaces one still
    // repeating.
    snprintf(sosRepeatBuffer, LORA_BUFFER_SIZE, "SOS|%s|%d|%.6f|%.6f|%s",
             pendingSosName.c_str(), pendingSosHasFix ? 1 : 0, pendingSosLat,
             pendingSosLng, pendingSosReason.c_str());
    if (!pendingSosHasFix) {
      Serial.println("LoRa: WARNING - no location from phone, sending without one.");
    }
    sosSendsRemaining = SOS_SEND_COUNT;
    nextSosSendMs = millis();
  }

  if (sosSendsRemaining > 0 && radioState == RADIO_RX &&
      (long)(millis() - nextSosSendMs) >= 0) {
    strncpy(loraTxBuffer, sosRepeatBuffer, LORA_BUFFER_SIZE);
    Serial.printf("LoRa: sending SOS (%d/%d) -> %s\n",
                  SOS_SEND_COUNT - sosSendsRemaining + 1, SOS_SEND_COUNT,
                  loraTxBuffer);
    sosSendsRemaining--;
    Radio.Sleep();
    Radio.Send((uint8_t *)loraTxBuffer, strlen(loraTxBuffer));
    radioState = RADIO_TX;
  } else if (sosSendsRemaining == 0 && stopPending &&
             radioState == RADIO_RX) {
    // SOS always wins the radio if both happen to be pending at once —
    // checked above as an "else if" so a real emergency is never delayed
    // behind a routine "can't continue" message.
    stopPending = false;
    // Truncate defensively so "STOP|<name>|<reason>" can never overflow
    // loraTxBuffer — the phone-side UI keeps the reason short, but the
    // firmware doesn't assume that.
    snprintf(loraTxBuffer, LORA_BUFFER_SIZE, "STOP|%s|%s",
             pendingStopName.c_str(), pendingStopReason.c_str());
    Serial.print("LoRa: sending STOP -> ");
    Serial.println(loraTxBuffer);
    Radio.Sleep();
    Radio.Send((uint8_t *)loraTxBuffer, strlen(loraTxBuffer));
    radioState = RADIO_TX;
  } else if (sosSendsRemaining == 0 && stopAckPending &&
             radioState == RADIO_RX) {
    // Lowest priority of the three — SOS and STOP both go first.
    stopAckPending = false;
    snprintf(loraTxBuffer, LORA_BUFFER_SIZE, "ACK|%s",
             pendingStopAckName.c_str());
    Serial.print("LoRa: sending ACK -> ");
    Serial.println(loraTxBuffer);
    Radio.Sleep();
    Radio.Send((uint8_t *)loraTxBuffer, strlen(loraTxBuffer));
    radioState = RADIO_TX;
  }

  if (alertPending) {
    alertPending = false;
    showPhoneSosAlert();
  }

  updateBuzzer();
  Radio.IrqProcess();
}
