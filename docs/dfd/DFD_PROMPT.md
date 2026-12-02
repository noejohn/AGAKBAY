Create a Level 0 (context diagram) and a Level 1 Data Flow Diagram for my capstone system "AGAKBAY", using Gane & Sarson notation, and output it as a single draw.io (.drawio) XML file with two pages ("Level 0 - Context Diagram" and "Level 1 - DFD").

SYSTEM: AGAKBAY is a Flutter hiking safety and companion app for Davao mountains, with an admin web dashboard and a Firebase backend (Auth, Firestore, Storage, Cloud Functions). Users are hikers, tour guides, and administrators. The app works offline using a local SQLite database and cached map tiles, and syncs when it is back online.

NOTATION RULES (follow strictly):
- External entity = square rectangle. Process = rounded rectangle with the number on top (1.0, 2.0 …). Data store = open-ended rectangle labeled "Dn | Name".
- Every flow has a noun-phrase label (data, not actions).
- No flow goes directly between two external entities, two data stores, or an external entity and a data store. Every flow passes through a process.
- Every process has at least one input and one output. Every data store is both written to and read from somewhere.
- Level 1 must balance with Level 0: the same external entities and the same external in/out flows.
- Lay out the diagram to minimize crossing lines: entities on the outside edges, processes in a 3x3 grid, data stores next to the processes that use them.

EXTERNAL ENTITIES
E1 Hiker; E2 Tour Guide; E3 Administrator; E4 Identity Providers (Auth0 / Google Sign-In / Firebase Auth); E5 Email Service (SMTP); E6 Google Gemini API; E7 Google Weather API (called through a Cloud Function); E8 OpenStreetMap Tile Server; E9 PSGC API (barangay directory); E10 Device GPS; E11 Heltec LoRa Device (connected over Bluetooth LE).

PROCESSES (Level 1)
1.0 Authenticate & Manage Account: sign-in, email verification code, profile, tour guide application
2.0 Explore Trails & Plan Hike: search, recommendations, weather risk, bookmarks, scheduled hikes
3.0 Manage Hike Room & Group Monitoring: create/join room, participants, BLE device status, stopped-hiker alerts
4.0 Handle SOS & Incident Reports: group SOS, solo/nearby SOS, hiker presence, incident reports
5.0 Track Hiking Activity: GPS route, live stats, points
6.0 Manage Offline Data & Sync: offline map download, pending queue, sync to cloud
7.0 Manage Community & Leaderboard: posts, comments, likes, trail submissions, leaderboard
8.0 Provide AI Companion (Agak / Kyrielle): RAG over the safety manual plus Gemini replies
9.0 Administer System: review tour guide applications and trail submissions, manage users, update incidents, barangays, audit log, admin password reset

DATA STORES
D1 Users & Profiles (users, public, points, activity)
D2 Verification & Reset Codes (email_verifications, admin_password_resets)
D3 Hike Rooms & BLE Devices (hike_rooms, participants, hike_room_history, bluetooth_devices)
D4 SOS Events & Presence (sos_events, solo_sos_events, hiker_presence)
D5 Incident Reports
D6 Notifications
D7 Mountain Trails (mountain_trails, mountain_organizers)
D8 Trail Submissions
D9 Community Posts (community_posts, comments, likes)
D10 Leaderboard
D11 Tour Guide Applications
D12 Admin Actions & Barangays (audit log, barangay directory)
D14 Cloud Storage (profile/post photos, guide ID documents)
D16 Local SQLite Database (activities, completed hikes, bookmarks, scheduled hikes, pending submissions and reports, preference profile)
D17 Offline Map Tile Cache
D18 Bundled App Assets (GPX trails, mountain catalog, safety manual)

KEY FLOWS
1.0: Hiker→credentials, profile details; →Hiker session, account status; Tour Guide→guide application + ID photos; ↔E4 sign-in request / ID token; →E5 verification code email; ↔D2; ↔D1; →D14 photos/ID docs; →D11 new application.
2.0: Hiker→search, filters, bookmark, schedule; →Hiker trail details, recommendations, weather risk; D7→trail data; D18→mountain catalog/GPX; ↔D16 bookmarks/history/schedule; ↔E7 coordinates / current conditions; D17→cached tiles.
3.0: Tour Guide→create room, start/end hike; →Tour Guide participant status, stopped-hiker alert; Hiker↔join code / room updates; ↔D3; ↔E11 hiker/guide info, stop command / connection and LoRa status; →D6 room notifications; receives live location from 5.0.
4.0: Hiker→SOS + reason, incident report; →Hiker nearby SOS alert, acknowledgement; Tour Guide→SOS acknowledgement; →Tour Guide SOS alert + location; E10→SOS location; ↔D4; →D5; →D16 queued report (offline); →D6; D3→room guide and participants; ↔E11 SOS command / LoRa SOS and ACK.
5.0: Hiker→start/stop tracking; →Hiker live route and stats; E10→location fixes; D7→trail route; →D16 activity, completed hike, points; →3.0 live location.
6.0: Hiker→download map request; →Hiker sync/download status; ↔E8 tile request / map tiles; →D17; ↔D16 read pending / mark synced; →D1 synced activity and points; →D5 synced incident reports; →D8 synced trail submissions; →D10 leaderboard update.
7.0: Hiker→posts, comments, likes, trail submission; →Hiker feed, leaderboard, notifications; ↔D9; →D14 post photos; D10→rankings; →D8 trail submission; →D16 queued submission (offline); ↔D6.
8.0: Hiker→chat question; →Hiker answer, tips, packing list; ↔E6 prompt + retrieved context / generated reply; D18→safety manual; D16→preference profile.
9.0: Administrator→review decisions, account actions, incident status; →Administrator dashboard data; ↔D11; D14→guide ID documents; ↔D8; →D7 publish approved trail; ↔D1 role change/suspend; ↔D5; ↔D12; ↔E9 region query / barangay list; →E5 admin reset code email; ↔D2; →D6 decision notifications.

LEVEL 0: a single process "0 AGAKBAY Hiking Safety & Companion System" with all 11 external entities and summarized in/out flows that match Level 1.

Output only the complete, valid .drawio XML (mxfile with two diagram pages, uncompressed), ready to open in diagrams.net.
