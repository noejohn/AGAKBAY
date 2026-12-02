Create a Context Diagram (Level 0 Data Flow Diagram) for my capstone system "AGAKBAY" using Gane & Sarson notation, and output it as a valid, uncompressed draw.io (.drawio) XML file.

SYSTEM: AGAKBAY is a hiking safety and companion system for Davao mountains: a Flutter mobile app, an admin web dashboard, and a Firebase backend. Firestore, Firebase Storage and the phone's local SQLite database are INTERNAL data stores, so they must NOT appear on the context diagram.

RULES (follow strictly):
- Exactly one process in the center, labeled "0 – AGAKBAY Hiking Safety & Companion System" (rounded rectangle).
- External entities are square rectangles placed around the process.
- Every flow is a one-way arrow with a noun-phrase label. Use two separate arrows when data goes both ways. No unlabeled double-headed arrows.
- Entities connect only to the process, never to each other.
- No data stores on this diagram.
- Arrange entities evenly around the process so no lines cross.

EXTERNAL ENTITIES AND FLOWS
E1 Hiker
  → System: credentials, profile, trail search, tracking start/stop, SOS, posts, chat questions
  ← System: trail info, recommendations, weather risk, live stats, alerts, community feed, AI replies
E2 Tour Guide
  → System: guide application with ID documents, hike room create/end, SOS acknowledgement
  ← System: room status, participant locations, SOS and stopped-hiker alerts
E3 Administrator
  → System: review decisions, account actions, incident status updates
  ← System: pending applications and submissions, incidents, audit log
E4 Identity Providers (Auth0 / Google Sign-In / Firebase Auth)
  ← System: sign-in request   → System: auth token / identity
E5 Email Service (SMTP)
  ← System: verification and password reset codes
E6 Google Gemini API
  ← System: prompt + safety context   → System: generated reply
E7 Google Weather API
  ← System: trail coordinates   → System: current conditions / forecast
E8 OpenStreetMap Tile Server
  ← System: tile request   → System: map tiles
E9 PSGC API (barangay directory)
  ← System: region query   → System: barangay list
E10 Device GPS
  → System: location fixes
E11 Heltec LoRa Device (via Bluetooth LE)
  ← System: hiker/guide info, SOS, stop command   → System: LoRa SOS, acknowledgement, status

Output only the complete .drawio XML (one mxfile, one diagram page), ready to open in diagrams.net.
