Create a system flowchart for my capstone app "AGAKBAY" (a Flutter hiking safety and companion app with a Firebase backend) and output it as one draw.io (.drawio) XML file with two pages: "Mobile App Flowchart" and "Admin Flowchart".

FLOWCHART RULES (follow strictly):
- Standard ANSI symbols: rounded terminator for START/END, rectangle for a process, parallelogram for input/output (user input or screen output), diamond for a decision, small circle for an on-page connector.
- Every decision is a diamond with labeled exits (Yes/No or the option names). A rectangle never has more than one exit.
- Every branch either loops back, ends at a connector, or ends at END. No dead ends.
- Use connector "A" for "return to Dashboard" and "B" for "return to Welcome Screen" instead of long return lines.
- Main path runs straight down the center. Feature branches fan out to the right. The SOS flow goes in its own lane on the left (color it red).
- Use orthogonal connectors and avoid crossing lines.

PAGE 1 – MOBILE APP
1. START → Open AGAKBAY App → Show splash screen and initialize Firebase → Decision "Already signed in?" (Yes → go to "Onboarding completed?"; No → Welcome Screen).
2. Welcome Screen → Decision "Choose option":
   - Sign up → Enter account details (I/O) → Create account and send 6-digit email code → Decision "Code valid?" (No → resend and loop; Yes → Onboarding).
   - Forgot password → Enter email (I/O) → Send password reset email → back to Log in.
   - Log in → Enter email & password / Google / Auth0 (I/O) → Decision "Log-in successful?" (No → Show error message → back to Log in).
3. Decision "Account suspended?" (Yes → Show Account Suspended screen → END) → Decision "Onboarding completed?" (No → Onboarding: set hiking preferences (I/O)) → Map Dashboard.
4. Map Dashboard → Decision "Select main feature": Explore, My Hikes, Community, Profile, Ask Agak, SOS.
5. EXPLORE: Search mountain / Near Me (I/O) → View trail details, route and difficulty → Choose preferred hike date (I/O) → Fetch weather forecast (Google Weather) → Display temperature, rain chance, wind and conditions (I/O) → Decision "Weather risk level?" (Good → continue; Caution / Not recommended → Show warning (I/O) → Decision "Proceed with hike anyway?" (No → A)) → Decision "Solo or group hike?" (Group → Create (guide) or join (hiker) Hike Room and wait for the guide to start) → Start Hiking Mode → Track GPS location, distance, duration and elevation → Decision "Internet available?" (Yes → Sync to cloud; No → Save to local database, sync later) → Decision "End hike?" (No → loop back to tracking; Yes → Show hiking summary and points (I/O) → Save completed hike record → A).
6. MY HIKES: View completed and recorded hikes (I/O) → View scheduled hikes (I/O) → A.
7. COMMUNITY: View community feed and leaderboard (I/O) → Post (with photo), like, comment, or submit a trail → A.
8. PROFILE: View profile and stats (I/O) → Decision "Choose action" (Manage → Edit profile / Download offline map / Apply as tour guide → A; Sign out → B).
9. ASK AGAK: Ask the AI companion a question (I/O) → Search safety manual and generate reply (Gemini) → Display answer and tips (I/O) → A.
10. SOS (left lane, from Dashboard or Hiking Mode): Press EMERGENCY SOS button → Choose SOS reason (I/O) → Decision "Confirm send?" (No → A) → Capture current location → Decision "Internet available?":
   - Yes → Decision "In an active Hike Room?" (Yes → Send SOS to Tour Guide via Hike Room; No → Send Nearby SOS to hikers in range) → Guide / nearby hikers see the alert and hiker location on the map.
   - No, or online send failed → Decision "LoRa device connected via Bluetooth?" (Yes → Transmit SOS over LoRa (Heltec device) → Guide's device receives the SOS and shows the alert and location; No → Show "SOS not sent – move to a signal area / call" (I/O)).
   - Then → SOS acknowledged by guide → Offer incident report (queued offline if no internet) (I/O) → A.

PAGE 2 – ADMIN DASHBOARD
START → Open AGAKBAY Admin Dashboard (web) → Enter admin email & password (I/O) → Decision "Valid admin account?" (No → Show error message → Decision "Forgot password?" (Yes → Send reset code by email and set new password → back to login; No → back to login)) → Admin Dashboard → Decision "Select module":
- Guide applications: View application and ID documents (I/O) → Decision "Approve?" → Approve: set role to Tour Guide / Reject with reason.
- Trail submissions: View submitted trail and route (I/O) → Decision "Approve?" → Approve: publish to Mountain Trails / Reject.
- Users: Search and view users (I/O) → Suspend / reactivate account or change role.
- Incidents & SOS: View incident reports and SOS events (I/O) → Update incident status.
- Barangays: Load barangays from PSGC API → Save barangay entry / assign user to barangay.
- Audit log: View audit log of admin actions (I/O) → A.
All modules except Audit log → Record action in audit log and notify affected user → A (back to Admin Dashboard).

Output only the complete, valid, uncompressed .drawio XML (an mxfile with two diagram pages), ready to open in diagrams.net.
