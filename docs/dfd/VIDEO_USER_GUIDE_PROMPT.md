You are a technical writer and video producer. Create a complete VIDEO USER GUIDE script and storyboard for my capstone mobile app "AGAKBAY". I will record the screens on my phone and add voice-over myself, so I need a guide I can follow shot by shot.

ABOUT THE APP
AGAKBAY is a hiking safety and companion app for mountains in Davao City, Philippines. It is built with Flutter and Firebase. It has three kinds of users:
- Hiker: finds trails, checks the weather, tracks hikes, joins group hikes, sends SOS, posts in the community.
- Tour Guide: creates and manages Hike Rooms, monitors hikers, receives SOS alerts (also through a Heltec LoRa device connected by Bluetooth).
- Administrator: uses a separate web Admin Dashboard to approve tour guides and trails, manage users and incidents.
The app also has "Agak", an animated AI companion that gives tips and answers hiking safety questions.

FEATURES TO COVER, IN THIS ORDER
1. Getting started: open the app, splash screen, Welcome Screen.
2. Sign up: enter name, email and password, then the 6-digit email verification code. Also show log in (email/password, Google, Auth0) and Forgot Password.
3. Onboarding: set hiking preferences (experience level, preferred difficulty), which Agak uses for recommendations.
4. Map Dashboard tour: bottom tabs Explore, My Hikes, Community, Profile; the Agak companion bubble; the red EMERGENCY SOS button.
5. Explore and plan a hike: search a mountain or use "Near Me", view trail details (route, distance, difficulty, elevation), bookmark a trail, pick a hike date, read the weather forecast and the risk badge (Good / Use caution / Not recommended), and schedule the hike.
6. Ask Agak: open the companion chat, ask a safety question (example: "What should I bring for a rainy hike?"), and see the answer, tips and packing list.
7. Solo hike tracking: start Hiking Mode, live GPS route with distance, duration and elevation, end the hike, then the hiking summary and points earned.
8. Group hike with a Tour Guide: the guide creates a Hike Room and shares the code, hikers join with the code, the guide starts the hike and watches participant locations, and a stopped-hiker alert appears.
9. Connecting the Heltec LoRa device (Tour Guide and Hiker): turn on Bluetooth, pair the device in the app, and check the connection status.
10. Emergency SOS: press SOS, choose a reason, confirm. Explain what happens in each case:
    - Online and in a Hike Room: the alert goes to the Tour Guide.
    - Online but solo: a Nearby SOS goes to hikers in range.
    - No internet: the SOS is sent over LoRa through the Bluetooth device.
    - The guide acknowledges, then the hiker fills in the incident report.
    Add a clear safety disclaimer that the app does not replace calling emergency services.
11. Offline use: download an offline map from Profile before the hike, hike without signal, and data syncs automatically when back online.
12. My Hikes: completed, recorded and scheduled hikes.
13. Community: view the feed and leaderboard, create a post with a photo, like and comment, submit a new trail for admin review.
14. Profile: edit profile and stats, apply as a Tour Guide (upload ID), sign out.
15. (Short bonus section) Admin Dashboard: log in, approve a tour guide application, approve a trail submission, update an incident report, view the audit log.

WHAT TO PRODUCE
A. Video overview: title, target audience (new hikers and tour guides), total length (aim for 8–10 minutes), and a chapter list with timestamps so I can add YouTube chapters.
B. Full storyboard as a table with these columns: Scene # | Timestamp | Screen to record (exact taps and swipes) | Voice-over narration (word for word) | On-screen text / callouts | Duration.
   - Narration should be friendly, simple and clear for first-time users. Short sentences, about 130 words per minute.
   - Each scene is 10–30 seconds long.
   - Mark where to zoom in, highlight a button, or blur personal info.
C. Intro hook (first 15 seconds) and outro (call to action, safety reminder, credits for the capstone team).
D. Recording checklist: test accounts to prepare (hiker, tour guide, admin), sample data needed (a scheduled hike, a hike room, a community post), phone settings (Do Not Disturb, full battery, location on), and how to demo SOS safely without alerting real people.
E. Suggested background music mood and transition style.
F. A separate short version (60–90 seconds) script for a promo or teaser reel.

Write the narration in English. Also give a Tagalog/Bisaya version of the narration for the short version only.
Format everything in clean Markdown with tables, ready to copy.
