// Database security tests: each test acts as a specific user (hiker, guide,
// admin, or signed out) talking DIRECTLY to Firestore — the way the Flutter
// app does for everything that doesn't go through a Cloud Function — and
// checks that firestore.rules allows or blocks it. Runs inside the local
// Firestore emulator via `npm run test:api`; never touches the live project.
const fs = require("node:fs");
const path = require("node:path");
const {
  initializeTestEnvironment,
  assertSucceeds,
  assertFails,
} = require("@firebase/rules-unit-testing");
const {
  doc,
  collection,
  getDocs,
  getDoc,
  limit,
  orderBy,
  query,
  setDoc,
  updateDoc,
  where,
  writeBatch,
  deleteField,
  deleteDoc,
  serverTimestamp,
  setLogLevel,
} = require("firebase/firestore");

// Every "CANNOT ..." test is SUPPOSED to be rejected with PERMISSION_DENIED
// — the client SDK would otherwise print a long warning for each one,
// burying the actual pass/fail results.
setLogLevel("silent");

const [host, port] = (process.env.FIRESTORE_EMULATOR_HOST || "127.0.0.1:8080").split(":");

let testEnv;

beforeAll(async () => {
  testEnv = await initializeTestEnvironment({
    projectId: "tunga-app-2026",
    firestore: {
      rules: fs.readFileSync(path.join(__dirname, "..", "..", "firestore.rules"), "utf8"),
      host,
      port: Number(port),
    },
  });
});

afterAll(async () => {
  await testEnv.cleanup();
});

beforeEach(async () => {
  await testEnv.clearFirestore();
});

// --- Who is making the request --------------------------------------------
const asHiker = () => testEnv.authenticatedContext("hiker-1").firestore();
const asOtherHiker = () => testEnv.authenticatedContext("hiker-2").firestore();
const asGuide = () => testEnv.authenticatedContext("guide-1").firestore();
const asSignedOut = () => testEnv.unauthenticatedContext().firestore();
const asTourismAdmin = () => testEnv
  .authenticatedContext("admin-1", { admin: true, adminRole: "tourism_admin" })
  .firestore();
const asMountainHead = (mountainName = "Mount Apo") => testEnv
  .authenticatedContext("mountain-head-1", {
    admin: true,
    adminRole: "mountain_head",
    managedMountainName: mountainName,
  })
  .firestore();

/** Writes starting data with the rules switched off (like the Admin SDK). */
async function seed(writes) {
  await testEnv.withSecurityRulesDisabled(async (context) => {
    const db = context.firestore();
    for (const [docPath, data] of Object.entries(writes)) {
      await setDoc(doc(db, docPath), data);
    }
  });
}

const activeRoom = {
  "hike_rooms/room-1": { guideId: "guide-1", status: "active", mountainName: "Mount Apo" },
  "hike_rooms/room-1/participants/hiker-1": { userId: "hiker-1", membershipStatus: "active" },
  "hike_rooms/room-1/participants/hiker-2": { userId: "hiker-2", membershipStatus: "active" },
};

// ---------------------------------------------------------------------------
describe("users — profiles and roles", () => {
  beforeEach(() => seed({
    "users/hiker-1": { fullName: "Juan", accountType: "hiker" },
    "users/hiker-2": { fullName: "Maria", accountType: "hiker" },
    "users/guide-1": { fullName: "Gina", accountType: "tour_guide" },
  }));

  test("a hiker can read their own profile", async () => {
    await assertSucceeds(getDoc(doc(asHiker(), "users/hiker-1")));
  });

  test("a hiker CANNOT read another hiker's profile", async () => {
    await assertFails(getDoc(doc(asHiker(), "users/hiker-2")));
  });

  test("a hiker can read a tour guide's profile", async () => {
    await assertSucceeds(getDoc(doc(asHiker(), "users/guide-1")));
  });

  test("a signed-out visitor CANNOT read any profile", async () => {
    await assertFails(getDoc(doc(asSignedOut(), "users/hiker-1")));
  });

  test("a new user can create their own hiker profile (the app's real sign-up data)", async () => {
    // Same fields as AuthDatabaseService's sign-up write in
    // lib/services/auth_database_service.dart.
    const db = testEnv.authenticatedContext("new-hiker").firestore();
    await assertSucceeds(setDoc(doc(db, "users/new-hiker"), {
      uid: "new-hiker",
      fullName: "New Hiker",
      username: "newhiker",
      email: "new@test.com",
      accountType: "hiker",
      role: "hiker",
      guideVerified: null,
      emailVerified: false,
      verificationMethod: "link",
      onboardingComplete: false,
      createdAt: serverTimestamp(),
      updatedAt: serverTimestamp(),
    }));
  });

  test("a new user CANNOT sign up as admin", async () => {
    const db = testEnv.authenticatedContext("sneaky").firestore();
    await assertFails(setDoc(doc(db, "users/sneaky"), { accountType: "admin" }));
  });

  test("a new user CANNOT sneak admin access into their sign-up", async () => {
    const db = testEnv.authenticatedContext("sneaky").firestore();
    await assertFails(setDoc(doc(db, "users/sneaky"), {
      accountType: "hiker", role: "hiker", adminAccess: true,
    }));
    await assertFails(setDoc(doc(db, "users/sneaky"), {
      accountType: "hiker", role: "hiker", adminRole: "tourism_admin",
    }));
  });

  test("a new user CANNOT sign up directly as a tour guide", async () => {
    const db = testEnv.authenticatedContext("sneaky").firestore();
    await assertFails(setDoc(doc(db, "users/sneaky"), { accountType: "tour_guide" }));
  });

  test("a hiker can update their own contact details", async () => {
    await assertSucceeds(updateDoc(doc(asHiker(), "users/hiker-1"), {
      contactNumber: "09171234567",
      emergencyContactName: "Mama",
    }));
  });

  test("a hiker CANNOT promote themself to tour guide", async () => {
    await assertFails(updateDoc(doc(asHiker(), "users/hiker-1"), { accountType: "tour_guide" }));
  });

  test("a hiker CANNOT give themself an admin role", async () => {
    await assertFails(updateDoc(doc(asHiker(), "users/hiker-1"), { adminRole: "tourism_admin" }));
  });

  test("a hiker CANNOT edit someone else's profile", async () => {
    await assertFails(updateDoc(doc(asHiker(), "users/hiker-2"), { fullName: "Hacked" }));
  });

  // ST-NF-005: another user's hike record can't be changed or deleted.
  test("a hiker can save their own hike record", async () => {
    await assertSucceeds(setDoc(doc(asHiker(), "users/hiker-1/hikes/h1"), {
      mountainName: "Mount Apo", distanceKm: 5.2, reachedSummit: true,
    }));
  });

  test("a hiker CANNOT read, add, change, or delete another user's hike records", async () => {
    await seed({ "users/hiker-2/hikes/h1": { mountainName: "Mount Apo", distanceKm: 5.2 } });
    const other = doc(asHiker(), "users/hiker-2/hikes/h1");
    await assertFails(getDoc(other));
    await assertFails(setDoc(doc(asHiker(), "users/hiker-2/hikes/fake"), { distanceKm: 99 }));
    await assertFails(updateDoc(other, { distanceKm: 99 }));
    await assertFails(deleteDoc(other));
  });

  test("hike records can't be altered after saving, even by their owner", async () => {
    await seed({ "users/hiker-1/hikes/h1": { mountainName: "Mount Apo", distanceKm: 5.2 } });
    await assertFails(updateDoc(doc(asHiker(), "users/hiker-1/hikes/h1"), { distanceKm: 99 }));
  });

  test("a hiker can upload their own offline GPS activity and its points", async () => {
    const db = asHiker();
    await assertSucceeds(setDoc(doc(db, "users/hiker-1/offline_activities/act-1"), {
      status: "finished", pointCount: 1, uploadComplete: false,
    }));
    await assertSucceeds(setDoc(doc(db, "users/hiker-1/offline_activities/act-1/points/00000000"), {
      lat: 7.0, lon: 125.0,
    }));
    await assertSucceeds(updateDoc(doc(db, "users/hiker-1/offline_activities/act-1"), {
      uploadComplete: true,
    }));
  });

  test("a hiker CANNOT read or write someone else's offline activities", async () => {
    await seed({ "users/hiker-2/offline_activities/act-1": { status: "finished" } });
    await assertFails(getDoc(doc(asHiker(), "users/hiker-2/offline_activities/act-1")));
    await assertFails(setDoc(doc(asHiker(), "users/hiker-2/offline_activities/act-2"), {
      status: "finished",
    }));
  });

  test("a hiker CANNOT read someone else's notifications", async () => {
    await seed({ "users/hiker-2/notifications/n1": { title: "Private" } });
    await assertFails(getDoc(doc(asHiker(), "users/hiker-2/notifications/n1")));
  });
});

// ---------------------------------------------------------------------------
describe("hike_rooms — rooms and participants", () => {
  test("a hiker (no admin claim, e.g. email sign-up) can read a hike room", async () => {
    await seed(activeRoom);
    await assertSucceeds(getDoc(doc(asHiker(), "hike_rooms/room-1")));
  });

  test("a hiker with an explicit admin:false claim (Auth0 sign-in) can read a hike room", async () => {
    await seed(activeRoom);
    const db = testEnv.authenticatedContext("hiker-1", { admin: false }).firestore();
    await assertSucceeds(getDoc(doc(db, "hike_rooms/room-1")));
  });

  test("a signed-out visitor CANNOT read a hike room", async () => {
    await seed(activeRoom);
    await assertFails(getDoc(doc(asSignedOut(), "hike_rooms/room-1")));
  });

  // Room creation must name an active barangay whose stored name matches
  // exactly (see the hike_rooms create rule), as the app's createRoom does.
  const activeBarangay = {
    "barangays/brgy-1": { name: "Barangay Uno", active: true },
  };

  test("a guide can create a room they own", async () => {
    await seed(activeBarangay);
    await assertSucceeds(setDoc(doc(asGuide(), "hike_rooms/new-room"), {
      guideId: "guide-1", status: "waiting",
      barangayId: "brgy-1", barangayName: "Barangay Uno",
    }));
  });

  test("a guide CANNOT create a room without a valid barangay", async () => {
    await seed(activeBarangay);
    await assertFails(setDoc(doc(asGuide(), "hike_rooms/no-brgy"), {
      guideId: "guide-1", status: "waiting",
    }));
    await assertFails(setDoc(doc(asGuide(), "hike_rooms/wrong-name"), {
      guideId: "guide-1", status: "waiting",
      barangayId: "brgy-1", barangayName: "Some Other Name",
    }));
  });

  test("nobody can create a room under someone else's name", async () => {
    await assertFails(setDoc(doc(asHiker(), "hike_rooms/fake-room"), {
      guideId: "guide-1", status: "waiting",
    }));
  });

  test("the guide can start their own room", async () => {
    await seed({ "hike_rooms/room-1": { guideId: "guide-1", status: "waiting" } });
    await assertSucceeds(updateDoc(doc(asGuide(), "hike_rooms/room-1"), { status: "active" }));
  });

  test("the guide CANNOT end a room directly (must use the endHikeRoom API)", async () => {
    await seed(activeRoom);
    await assertFails(updateDoc(doc(asGuide(), "hike_rooms/room-1"), { status: "ended" }));
  });

  test("a hiker CANNOT change a room's status", async () => {
    await seed(activeRoom);
    await assertFails(updateDoc(doc(asHiker(), "hike_rooms/room-1"), { status: "waiting" }));
  });

  test("a hiker can join a room as themself", async () => {
    await seed({
      "hike_rooms/room-1": { guideId: "guide-1", status: "waiting" },
      "users/hiker-1": {
        contactNumber: "09171234567",
        emergencyContactName: "Emergency Contact",
        emergencyContactPhone: "09179876543",
      },
    });
    await assertSucceeds(setDoc(doc(asHiker(), "hike_rooms/room-1/participants/hiker-1"), {
      userId: "hiker-1", membershipStatus: "active",
    }));
  });

  // Mirrors HikeRoomService.joinRoom exactly: code lookup query, then one
  // batch writing the participant doc, the user's room pointer and the
  // room's updatedAt.
  test("a hiker can join through the app's full joinRoom flow", async () => {
    await seed({
      "hike_rooms/room-1": {
        guideId: "guide-1",
        status: "waiting",
        roomCode: "979335",
        mountainName: "Mount Apo",
      },
      "users/hiker-1": {
        accountType: "hiker",
        role: "hiker",
        contactNumber: "09171234567",
        emergencyContactName: "Emergency Contact",
        emergencyContactPhone: "09179876543",
      },
    });
    const db = asHiker();
    await assertSucceeds(getDoc(doc(db, "users/hiker-1")));
    const found = await assertSucceeds(getDocs(query(
      collection(db, "hike_rooms"),
      where("roomCode", "==", "979335"),
      limit(1),
    )));
    expect(found.docs).toHaveLength(1);
    const batch = writeBatch(db);
    batch.set(doc(db, "hike_rooms/room-1/participants/hiker-1"), {
      userId: "hiker-1",
      name: "Hiker",
      role: "hiker",
      deviceStatus: "not_connected",
      membershipStatus: "active",
      activityStatus: "in_room",
      joinedAt: serverTimestamp(),
    });
    batch.update(doc(db, "users/hiker-1"), { activeHikeRoomId: "room-1" });
    batch.update(doc(db, "hike_rooms/room-1"), { updatedAt: serverTimestamp() });
    await assertSucceeds(batch.commit());
  });

  test("a hiker CANNOT join a room without complete safety details", async () => {
    await seed({
      "hike_rooms/room-1": { guideId: "guide-1", status: "waiting" },
      "users/hiker-1": { contactNumber: "09171234567" },
    });
    await assertFails(setDoc(doc(asHiker(), "hike_rooms/room-1/participants/hiker-1"), {
      userId: "hiker-1", membershipStatus: "active",
    }));
  });

  test("a hiker CANNOT add someone else to a room", async () => {
    await seed({ "hike_rooms/room-1": { guideId: "guide-1", status: "waiting" } });
    await assertFails(setDoc(doc(asHiker(), "hike_rooms/room-1/participants/hiker-2"), {
      userId: "hiker-2", membershipStatus: "active",
    }));
  });

  test("a hiker can update their own participant record (e.g. end hike)", async () => {
    await seed(activeRoom);
    await assertSucceeds(updateDoc(doc(asHiker(), "hike_rooms/room-1/participants/hiker-1"), {
      membershipStatus: "stopped", stopReason: "Too tired",
    }));
  });

  test("a hiker CANNOT edit another hiker's participant record", async () => {
    await seed(activeRoom);
    await assertFails(updateDoc(doc(asHiker(), "hike_rooms/room-1/participants/hiker-2"), {
      membershipStatus: "kicked",
    }));
  });

  test.each(["active", "stopped"])(
    "the guide can remove a %s hiker and clear their room pointer atomically",
    async (membershipStatus) => {
      await seed({
        ...activeRoom,
        "hike_rooms/room-1/participants/hiker-2": {
          userId: "hiker-2",
          membershipStatus,
        },
        "users/hiker-2": {
          accountType: "hiker",
          activeHikeRoomId: "room-1",
        },
      });

      const db = asGuide();
      const batch = writeBatch(db);
      batch.update(doc(db, "hike_rooms/room-1/participants/hiker-2"), {
        membershipStatus: "removed",
        removedBy: "guide-1",
        removedAt: serverTimestamp(),
        updatedAt: serverTimestamp(),
      });
      batch.update(doc(db, "users/hiker-2"), {
        activeHikeRoomId: deleteField(),
      });
      batch.update(doc(db, "hike_rooms/room-1"), {
        updatedAt: serverTimestamp(),
      });

      await assertSucceeds(batch.commit());
      const participant = await getDoc(
        doc(db, "hike_rooms/room-1/participants/hiker-2"),
      );
      expect(participant.data().membershipStatus).toBe("removed");
    },
  );

  // --- Rejoining and status transitions ------------------------------------
  const safeHiker = {
    accountType: "hiker",
    contactNumber: "09171234567",
    emergencyContactName: "Emergency Contact",
    emergencyContactPhone: "09179876543",
  };
  const rejoinRecord = {
    userId: "hiker-1",
    name: "Juan",
    role: "hiker",
    deviceStatus: "not_connected",
    membershipStatus: "active",
    activityStatus: "in_room",
  };

  test("a hiker the guide removed CANNOT rejoin by entering the code again", async () => {
    await seed({
      "hike_rooms/room-1": { guideId: "guide-1", status: "waiting" },
      "hike_rooms/room-1/participants/hiker-1": {
        userId: "hiker-1", role: "hiker", membershipStatus: "removed",
      },
      "users/hiker-1": safeHiker,
    });
    await assertFails(setDoc(
      doc(asHiker(), "hike_rooms/room-1/participants/hiker-1"),
      rejoinRecord,
    ));
  });

  test("a removed hiker CANNOT edit their frozen record at all", async () => {
    await seed({
      "hike_rooms/room-1": { guideId: "guide-1", status: "active" },
      "hike_rooms/room-1/participants/hiker-1": {
        userId: "hiker-1", role: "hiker", membershipStatus: "removed",
      },
    });
    await assertFails(updateDoc(
      doc(asHiker(), "hike_rooms/room-1/participants/hiker-1"),
      { latitude: 7.0, longitude: 125.0 },
    ));
  });

  test("a hiker who left on their own can rejoin a waiting room", async () => {
    await seed({
      "hike_rooms/room-1": { guideId: "guide-1", status: "waiting" },
      "hike_rooms/room-1/participants/hiker-1": {
        userId: "hiker-1", role: "hiker", membershipStatus: "left",
      },
      "users/hiker-1": safeHiker,
    });
    await assertSucceeds(setDoc(
      doc(asHiker(), "hike_rooms/room-1/participants/hiker-1"),
      rejoinRecord,
    ));
  });

  test("a hiker who left CANNOT rejoin once the hike has started", async () => {
    await seed({
      "hike_rooms/room-1": { guideId: "guide-1", status: "active" },
      "hike_rooms/room-1/participants/hiker-1": {
        userId: "hiker-1", role: "hiker", membershipStatus: "left",
      },
      "users/hiker-1": safeHiker,
    });
    await assertFails(setDoc(
      doc(asHiker(), "hike_rooms/room-1/participants/hiker-1"),
      rejoinRecord,
    ));
  });

  test.each(["active", "ended"])(
    "a hiker CANNOT join a room that is already %s",
    async (status) => {
      await seed({
        "hike_rooms/room-1": { guideId: "guide-1", status },
        "users/hiker-1": safeHiker,
      });
      await assertFails(setDoc(
        doc(asHiker(), "hike_rooms/room-1/participants/hiker-1"),
        rejoinRecord,
      ));
    },
  );

  test("a hiker CANNOT bring a stopped record back to active", async () => {
    await seed({
      ...activeRoom,
      "hike_rooms/room-1/participants/hiker-1": {
        userId: "hiker-1", membershipStatus: "stopped",
      },
    });
    await assertFails(updateDoc(
      doc(asHiker(), "hike_rooms/room-1/participants/hiker-1"),
      { membershipStatus: "active" },
    ));
  });

  test("a hiker CANNOT promote their own participant role", async () => {
    await seed(activeRoom);
    await assertFails(updateDoc(
      doc(asHiker(), "hike_rooms/room-1/participants/hiker-1"),
      { role: "tour_guide" },
    ));
  });

  // The hiker's own everyday updates must keep working.
  test.each([
    ["share location", "active", { latitude: 7.0, longitude: 125.0, lastLocationAt: serverTimestamp() }],
    ["start hiking", "active", { activityStatus: "hiking", hikingStartedAt: serverTimestamp() }],
    ["accept the policy", "active", { policyAcceptedAt: serverTimestamp() }],
    ["leave the room", "active", { membershipStatus: "left", leftAt: serverTimestamp() }],
    ["leave after stopping", "stopped", { membershipStatus: "left", leftAt: serverTimestamp() }],
    ["stop again with a new reason", "stopped", { membershipStatus: "stopped", stopReason: "Knee pain" }],
  ])("a hiker can still %s", async (_label, membershipStatus, update) => {
    await seed({
      ...activeRoom,
      "hike_rooms/room-1/participants/hiker-1": {
        userId: "hiker-1", role: "hiker", membershipStatus,
      },
    });
    await assertSucceeds(updateDoc(
      doc(asHiker(), "hike_rooms/room-1/participants/hiker-1"),
      { ...update, updatedAt: serverTimestamp() },
    ));
  });

  test("the guide can still acknowledge a stopped hiker", async () => {
    await seed({
      ...activeRoom,
      "hike_rooms/room-1/participants/hiker-1": {
        userId: "hiker-1", membershipStatus: "stopped",
      },
    });
    await assertSucceeds(updateDoc(
      doc(asGuide(), "hike_rooms/room-1/participants/hiker-1"),
      { stopAcknowledgedBy: "guide-1", stopAcknowledgedAt: serverTimestamp() },
    ));
  });

  // Mirrors HikeRoomService.createRoom: room, guide participant record and
  // the guide's room pointer in one batch (guide has no safety details).
  test("a guide can still create a room through the app's full createRoom flow", async () => {
    await seed({
      "users/guide-1": { accountType: "tour_guide" },
      "barangays/brgy-1": { name: "Barangay Uno", active: true },
    });
    const db = asGuide();
    const batch = writeBatch(db);
    batch.set(doc(db, "hike_rooms/new-room"), {
      roomCode: "123456", guideId: "guide-1", status: "waiting",
      mountainName: "Mount Apo", createdAt: serverTimestamp(),
      barangayId: "brgy-1", barangayName: "Barangay Uno",
    });
    batch.set(doc(db, "hike_rooms/new-room/participants/guide-1"), {
      userId: "guide-1", name: "Gina", role: "tour_guide",
      deviceStatus: "not_connected", membershipStatus: "active",
      activityStatus: "in_room", joinedAt: serverTimestamp(),
    });
    batch.update(doc(db, "users/guide-1"), { activeHikeRoomId: "new-room" });
    await assertSucceeds(batch.commit());
  });
});

// ---------------------------------------------------------------------------
describe("sos_events — emergency alerts", () => {
  beforeEach(() => seed({
    ...activeRoom,
    "hike_rooms/room-1/sos_events/sos-1": {
      senderId: "hiker-1", latitude: 7.0, longitude: 125.0, status: "sent",
    },
  }));

  test("a hiker in the room can read its SOS alerts", async () => {
    await assertSucceeds(getDoc(doc(asOtherHiker(), "hike_rooms/room-1/sos_events/sos-1")));
  });

  test("a hiker CANNOT create an SOS directly (must use the sendSosEvent API)", async () => {
    await assertFails(setDoc(doc(asHiker(), "hike_rooms/room-1/sos_events/fake"), {
      senderId: "hiker-1", latitude: 7.0, longitude: 125.0, status: "sent",
    }));
  });

  test("the guide can acknowledge an SOS", async () => {
    await assertSucceeds(updateDoc(doc(asGuide(), "hike_rooms/room-1/sos_events/sos-1"), {
      status: "acknowledged", acknowledgedBy: "guide-1", acknowledgedAt: serverTimestamp(),
    }));
  });

  test("the guide CANNOT alter the SOS location", async () => {
    await assertFails(updateDoc(doc(asGuide(), "hike_rooms/room-1/sos_events/sos-1"), {
      latitude: 0,
    }));
  });

  test("a hiker CANNOT acknowledge an SOS", async () => {
    await assertFails(updateDoc(doc(asOtherHiker(), "hike_rooms/room-1/sos_events/sos-1"), {
      status: "acknowledged",
    }));
  });

  test("nobody can read the SOS cooldown records", async () => {
    await seed({ "hike_rooms/room-1/sos_cooldowns/hiker-1": { nextAllowedAt: 1 } });
    await assertFails(getDoc(doc(asHiker(), "hike_rooms/room-1/sos_cooldowns/hiker-1")));
  });
});

describe("incident_reports — guide reports", () => {
  beforeEach(() => seed({
    "users/guide-1": { accountType: "tour_guide" },
    "incident_reports/report-1": {
      guideId: "guide-1",
      mountainName: "Mount Apo",
      status: "submitted",
      createdAt: new Date("2026-10-08T00:00:00Z"),
    },
    "incident_reports/report-2": {
      guideId: "guide-1",
      mountainName: "Mount Talomo",
      status: "submitted",
      createdAt: new Date("2026-10-07T00:00:00Z"),
    },
    "notifications/incident-1": {
      type: "incident_report",
      mountainName: "Mount Apo",
      isRead: false,
    },
    "users/guide-1/notifications/incident-status": {
      type: "incident_report_status",
      reportId: "report-1",
      status: "responded",
      read: false,
    },
  }));

  test("the guide who filed the report can read its updated filed status", async () => {
    await assertSucceeds(
      getDoc(doc(asGuide(), "incident_reports/report-1")),
    );
    await assertSucceeds(
      getDoc(doc(asGuide(), "users/guide-1/notifications/incident-status")),
    );
    await assertFails(
      getDoc(doc(asOtherHiker(), "incident_reports/report-1")),
    );
  });

  test("the Mountain Head can read incident reports for their assigned mountain", async () => {
    await assertSucceeds(
      getDoc(doc(asMountainHead(), "incident_reports/report-1")),
    );
    await assertFails(
      getDoc(doc(asMountainHead(), "incident_reports/report-2")),
    );
  });

  test("the report dashboard query is scoped to the Mountain Head's mountain", async () => {
    const reports = query(
      collection(asMountainHead(), "incident_reports"),
      where("mountainName", "==", "Mount Apo"),
      orderBy("createdAt", "desc"),
      limit(100),
    );
    const result = await assertSucceeds(getDocs(reports));
    expect(result.docs.map((report) => report.id)).toEqual(["report-1"]);

    await assertFails(
      getDocs(
        query(
          collection(asMountainHead(), "incident_reports"),
          orderBy("createdAt", "desc"),
          limit(100),
        ),
      ),
    );
  });

  test("Tourism Admin can query reports across mountains", async () => {
    const result = await assertSucceeds(
      getDocs(
        query(
          collection(asTourismAdmin(), "incident_reports"),
          orderBy("createdAt", "desc"),
          limit(100),
        ),
      ),
    );
    expect(result.size).toBe(2);
  });

  test("only the assigned Mountain Head can read its incident notification", async () => {
    await assertSucceeds(
      getDoc(doc(asMountainHead(), "notifications/incident-1")),
    );
    await assertFails(
      getDoc(
        doc(asMountainHead("Mount Talomo"), "notifications/incident-1"),
      ),
    );
  });

  test("clients CANNOT create or change incident reports", async () => {
    await assertFails(setDoc(doc(asGuide(), "incident_reports/report-3"), {
      guideId: "guide-1",
      mountainName: "Mount Apo",
      status: "submitted",
    }));
    await assertFails(
      updateDoc(doc(asGuide(), "incident_reports/report-1"), {
        status: "edited",
      }),
    );
  });
});

describe("hike_room_history — admin-only records", () => {
  beforeEach(() => seed({
    "hike_room_history/room-1": {
      mountainName: "Mount Apo",
      guideId: "guide-1",
      participants: [{ userId: "hiker-1", name: "Juan" }],
    },
    "hike_room_history/room-2": {
      mountainName: "Mount Talomo",
      guideId: "guide-1",
      participants: [],
    },
  }));

  test("admins can read history only for their permitted scope", async () => {
    await assertSucceeds(
      getDoc(doc(asTourismAdmin(), "hike_room_history/room-1")),
    );
    await assertSucceeds(
      getDoc(doc(asMountainHead(), "hike_room_history/room-1")),
    );
    await assertFails(
      getDoc(doc(asMountainHead("Mount Talomo"), "hike_room_history/room-1")),
    );
    await assertFails(getDoc(doc(asGuide(), "hike_room_history/room-1")));
    await assertFails(getDoc(doc(asHiker(), "hike_room_history/room-1")));
  });

  test("clients CANNOT create or modify hike history", async () => {
    await assertFails(setDoc(doc(asTourismAdmin(), "hike_room_history/room-3"), {
      mountainName: "Mount Apo",
    }));
    await assertFails(
      updateDoc(doc(asTourismAdmin(), "hike_room_history/room-1"), {
        guideName: "Changed",
      }),
    );
  });
});

// ---------------------------------------------------------------------------
describe("hiker_presence — live location privacy", () => {
  test("a hiker can share their own location", async () => {
    await assertSucceeds(setDoc(doc(asHiker(), "hiker_presence/hiker-1"), {
      latitude: 7.0, longitude: 125.0, updatedAt: serverTimestamp(),
    }));
  });

  test("a hiker CANNOT read another hiker's location", async () => {
    await seed({ "hiker_presence/hiker-2": { latitude: 7.0, longitude: 125.0 } });
    await assertFails(getDoc(doc(asHiker(), "hiker_presence/hiker-2")));
  });

  test("a hiker CANNOT post a location for someone else", async () => {
    await assertFails(setDoc(doc(asHiker(), "hiker_presence/hiker-2"), {
      latitude: 7.0, longitude: 125.0, updatedAt: serverTimestamp(),
    }));
  });

  test("a hiker CANNOT attach extra data to their location", async () => {
    await assertFails(setDoc(doc(asHiker(), "hiker_presence/hiker-1"), {
      latitude: 7.0, longitude: 125.0, updatedAt: serverTimestamp(), name: "extra",
    }));
  });

  test("a hiker can stop sharing (delete) their own location", async () => {
    await seed({ "hiker_presence/hiker-1": { latitude: 7.0, longitude: 125.0 } });
    await assertSucceeds(deleteDoc(doc(asHiker(), "hiker_presence/hiker-1")));
  });
});

// ---------------------------------------------------------------------------
describe("tour guide applications and admin data", () => {
  test("a hiker can submit a pending tour guide application", async () => {
    await assertSucceeds(setDoc(doc(asHiker(), "tour_guide_applications/app-1"), {
      uid: "hiker-1", status: "pending",
    }));
  });

  test("a hiker CANNOT submit an already-approved application", async () => {
    await assertFails(setDoc(doc(asHiker(), "tour_guide_applications/app-1"), {
      uid: "hiker-1", status: "approved",
    }));
  });

  test("a hiker CANNOT approve their own application later", async () => {
    await seed({ "tour_guide_applications/app-1": { uid: "hiker-1", status: "pending" } });
    await assertFails(updateDoc(doc(asHiker(), "tour_guide_applications/app-1"), {
      status: "approved",
    }));
  });

  test("another hiker CANNOT read someone's application (contains a government ID)", async () => {
    await seed({ "tour_guide_applications/app-1": { uid: "hiker-1", status: "pending" } });
    await assertFails(getDoc(doc(asOtherHiker(), "tour_guide_applications/app-1")));
  });

  test("a hiker CANNOT read the admin audit log", async () => {
    await seed({ "admin_actions/a1": { action: "approve" } });
    await assertFails(getDoc(doc(asHiker(), "admin_actions/a1")));
  });

  test("nobody — not even an admin — can read password reset codes", async () => {
    await seed({ "admin_password_resets/r1": { uid: "admin-1", codeHash: "abc" } });
    await assertFails(getDoc(doc(asTourismAdmin(), "admin_password_resets/r1")));
    await assertFails(getDoc(doc(asHiker(), "admin_password_resets/r1")));
  });

  test("a Tourism Admin can read the admin audit log", async () => {
    await seed({ "admin_actions/a1": { action: "approve" } });
    await assertSucceeds(getDoc(doc(asTourismAdmin(), "admin_actions/a1")));
  });
});

// ---------------------------------------------------------------------------
describe("community_posts", () => {
  const post = {
    authorId: "hiker-1", authorName: "Juan", content: "Great hike!",
    mountainName: "Mount Apo", likeCount: 0, commentCount: 0,
  };

  test("a hiker can create a post as themself", async () => {
    await assertSucceeds(setDoc(doc(asHiker(), "community_posts/p1"), post));
  });

  test("a hiker CANNOT post under someone else's name", async () => {
    await assertFails(setDoc(doc(asOtherHiker(), "community_posts/p1"), post));
  });

  test("another hiker can like a post (+1)", async () => {
    await seed({ "community_posts/p1": post });
    await assertSucceeds(updateDoc(doc(asOtherHiker(), "community_posts/p1"), { likeCount: 1 }));
  });

  test("another hiker CANNOT inflate the like count (+5)", async () => {
    await seed({ "community_posts/p1": post });
    await assertFails(updateDoc(doc(asOtherHiker(), "community_posts/p1"), { likeCount: 5 }));
  });

  test("another hiker CANNOT edit the post's content", async () => {
    await seed({ "community_posts/p1": post });
    await assertFails(updateDoc(doc(asOtherHiker(), "community_posts/p1"), { content: "Hacked" }));
  });

  test("another hiker CANNOT delete someone else's post", async () => {
    await seed({ "community_posts/p1": post });
    await assertFails(deleteDoc(doc(asOtherHiker(), "community_posts/p1")));
  });
});

// ---------------------------------------------------------------------------
describe("default deny", () => {
  test("any collection not listed in the rules is blocked", async () => {
    await assertFails(setDoc(doc(asHiker(), "random_collection/x"), { a: 1 }));
  });
});
