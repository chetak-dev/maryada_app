// Security-rules tests for the four audit findings, plus guards that the
// legitimate flows around them keep working. Run with `npm test` from
// backend/ (starts the Firestore emulator, then this file).
import { readFileSync } from 'node:fs';
import { after, before, beforeEach, describe, it } from 'node:test';
import {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
} from '@firebase/rules-unit-testing';
import {
  collection,
  deleteDoc,
  doc,
  getDoc,
  getDocs,
  query,
  serverTimestamp,
  setDoc,
  Timestamp,
  updateDoc,
  where,
} from 'firebase/firestore';

const PROJECT = 'demo-guardnest-rules';
const [host, port] = (process.env.FIRESTORE_EMULATOR_HOST ?? '127.0.0.1:8787').split(':');

const ADMIN = { uid: 'admin-1', email: 'chetakkumarpradhan@gmail.com' };
const PARENT = { uid: 'parent-1', email: 'parent@example.com' };
const OTHER = { uid: 'parent-2', email: 'other@example.com' };
const DEVICE = { uid: 'device-1' };
const STRANGER = { uid: 'device-9' };

const FAM = 'fam-a';
const FAM_B = 'fam-b';
const CHILD = 'child-1';

let env;

const seed = (fn) => env.withSecurityRulesDisabled(async (ctx) => fn(ctx.firestore()));
const as = (user) =>
  user.email
    ? env.authenticatedContext(user.uid, { email: user.email, email_verified: true }).firestore()
    : env.authenticatedContext(user.uid, { firebase: { sign_in_provider: 'anonymous' } }).firestore();

before(async () => {
  env = await initializeTestEnvironment({
    projectId: PROJECT,
    firestore: {
      host,
      port: Number(port),
      rules: readFileSync(new URL('../firestore.rules', import.meta.url), 'utf8'),
    },
  });
});

after(async () => {
  await env.cleanup();
});

beforeEach(async () => {
  await env.clearFirestore();
  await seed(async (db) => {
    await setDoc(doc(db, 'users', ADMIN.uid), {
      email: ADMIN.email, role: 'siteAdmin', access: 'edit', maxChildren: 1000, suspended: false,
    });
    await setDoc(doc(db, 'users', PARENT.uid), {
      email: PARENT.email, role: 'orgAdmin', access: 'edit', maxChildren: 5,
      suspended: false, familyId: FAM, tagId: '', inviteCode: PARENT.email,
    });
    await setDoc(doc(db, 'users', OTHER.uid), {
      email: OTHER.email, role: 'orgAdmin', access: 'edit', maxChildren: 5,
      suspended: false, familyId: FAM_B, tagId: '', inviteCode: OTHER.email,
    });
    await setDoc(doc(db, 'families', FAM), { name: 'A', ownerUid: PARENT.uid, parentUids: [PARENT.uid] });
    await setDoc(doc(db, 'families', FAM_B), { name: 'B', ownerUid: OTHER.uid, parentUids: [OTHER.uid] });
    await setDoc(doc(db, 'families', FAM, 'children', CHILD), {
      name: 'Kid', paired: true, deviceUid: DEVICE.uid,
    });
    await setDoc(doc(db, 'devices', DEVICE.uid), { familyId: FAM, childId: CHILD });
    await setDoc(doc(db, 'invites', PARENT.email), {
      email: PARENT.email, access: 'edit', maxChildren: 5, familyId: FAM, tagId: '', used: true,
    });
    await setDoc(doc(db, 'invites', OTHER.email), {
      email: OTHER.email, access: 'edit', maxChildren: 5, familyId: FAM_B, tagId: '', used: false,
    });
  });
});

describe('#1 a guardian cannot move themselves to another family', () => {
  it('rejects a self-update that changes familyId', async () => {
    await assertFails(updateDoc(doc(as(PARENT), 'users', PARENT.uid), { familyId: FAM_B }));
  });

  it('rejects a self-update that changes tagId', async () => {
    await assertFails(updateDoc(doc(as(PARENT), 'users', PARENT.uid), { tagId: 'teens' }));
  });

  it('still lets a guardian update harmless fields on their own record', async () => {
    await assertSucceeds(updateDoc(doc(as(PARENT), 'users', PARENT.uid), { name: 'Pat' }));
  });

  it('still lets the site admin reassign a guardian', async () => {
    await assertSucceeds(updateDoc(doc(as(ADMIN), 'users', PARENT.uid), { familyId: FAM_B, tagId: 't' }));
  });
});

describe('#2 invites are visible only to their recipient and the site admin', () => {
  it('an anonymous device cannot read a grant', async () => {
    await assertFails(getDoc(doc(as(DEVICE), 'invites', OTHER.email)));
  });

  it('a guardian cannot read someone else\'s grant', async () => {
    await assertFails(getDoc(doc(as(PARENT), 'invites', OTHER.email)));
  });

  it('a guardian cannot list all grants', async () => {
    await assertFails(getDocs(collection(as(PARENT), 'invites')));
  });

  it('a signed-in person can read their own grant by id and by email', async () => {
    await assertSucceeds(getDoc(doc(as(OTHER), 'invites', OTHER.email)));
    await assertSucceeds(
      getDocs(query(collection(as(OTHER), 'invites'), where('email', '==', OTHER.email))),
    );
  });

  it('the site admin still lists every grant', async () => {
    await assertSucceeds(getDocs(collection(as(ADMIN), 'invites')));
  });

  it('only the recipient can burn their grant, and only as themselves', async () => {
    await assertFails(
      setDoc(doc(as(PARENT), 'invites', OTHER.email),
        { used: true, usedBy: PARENT.uid, usedAt: serverTimestamp() }, { merge: true }),
    );
    await assertFails(
      setDoc(doc(as(OTHER), 'invites', OTHER.email),
        { used: true, usedBy: 'someone-else', usedAt: serverTimestamp() }, { merge: true }),
    );
    await assertSucceeds(
      setDoc(doc(as(OTHER), 'invites', OTHER.email),
        { used: true, usedBy: OTHER.uid, usedAt: serverTimestamp() }, { merge: true }),
    );
  });
});

describe('#3 a paired device cannot loosen its own app rules', () => {
  it('rejects a device writing the child\'s appRules', async () => {
    await assertFails(
      setDoc(doc(as(DEVICE), 'families', FAM, 'children', CHILD, 'appRules', 'com.whatsapp'),
        { blocked: false }),
    );
  });

  it('rejects a device deleting a child appRule', async () => {
    await seed((db) =>
      setDoc(doc(db, 'families', FAM, 'children', CHILD, 'appRules', 'com.whatsapp'), { blocked: true }));
    await assertFails(
      deleteDoc(doc(as(DEVICE), 'families', FAM, 'children', CHILD, 'appRules', 'com.whatsapp')),
    );
  });

  it('a device still reads its rules and writes its reports and heartbeat', async () => {
    await assertSucceeds(
      getDoc(doc(as(DEVICE), 'families', FAM, 'children', CHILD, 'appRules', 'com.whatsapp')),
    );
    await assertSucceeds(
      setDoc(doc(as(DEVICE), 'families', FAM, 'children', CHILD, 'reports', `webHistory-${DEVICE.uid}`),
        { visited: [], updatedAt: serverTimestamp() }, { merge: true }),
    );
    await assertSucceeds(
      setDoc(doc(as(DEVICE), 'families', FAM, 'children', CHILD),
        { deviceUid: DEVICE.uid, online: true, lastSeenAt: serverTimestamp() }, { merge: true }),
    );
  });

  it('an editing guardian still writes the child\'s appRules', async () => {
    await assertSucceeds(
      setDoc(doc(as(PARENT), 'families', FAM, 'children', CHILD, 'appRules', 'com.whatsapp'),
        { blocked: true }),
    );
  });
});

describe('#4 pairing codes expire on the server too', () => {
  const claim = (user, code) =>
    setDoc(doc(as(user), 'families', FAM, 'children', 'child-2'), {
      paired: true, deviceUid: user.uid, pairingCode: code, online: true,
    }, { merge: true });

  beforeEach(() =>
    seed(async (db) => {
      await setDoc(doc(db, 'families', FAM, 'children', 'child-2'), { name: 'Kid 2', paired: false });
      await setDoc(doc(db, 'pairingCodes', 'FRESH1'), {
        familyId: FAM, childId: 'child-2', used: false,
        expiresAt: Timestamp.fromMillis(Date.now() + 10 * 60_000),
      });
      await setDoc(doc(db, 'pairingCodes', 'STALE1'), {
        familyId: FAM, childId: 'child-2', used: false,
        expiresAt: Timestamp.fromMillis(Date.now() - 60_000),
      });
      await setDoc(doc(db, 'pairingCodes', 'NOEXP1'), {
        familyId: FAM, childId: 'child-2', used: false,
      });
    }));

  it('rejects a claim with an expired code', async () => {
    await assertFails(claim(STRANGER, 'STALE1'));
  });

  it('rejects a claim with a code that carries no expiry', async () => {
    await assertFails(claim(STRANGER, 'NOEXP1'));
  });

  it('accepts a claim with a live code', async () => {
    await assertSucceeds(claim(STRANGER, 'FRESH1'));
  });

  it('rejects a claim for a different child than the code names', async () => {
    await assertFails(
      setDoc(doc(as(STRANGER), 'families', FAM, 'children', CHILD), {
        paired: true, deviceUid: STRANGER.uid, pairingCode: 'FRESH1',
      }, { merge: true }),
    );
  });
});

describe('regression guards around the touched rules', () => {
  it('a second guardian can still join the family their grant names', async () => {
    await seed((db) =>
      setDoc(doc(db, 'users', 'parent-3'), {
        email: 'third@example.com', role: 'orgAdmin', access: 'edit', maxChildren: 5,
        suspended: false, familyId: FAM, tagId: '',
      }));
    const third = as({ uid: 'parent-3', email: 'third@example.com' });
    await assertSucceeds(
      updateDoc(doc(third, 'families', FAM), { parentUids: [PARENT.uid, 'parent-3'] }),
    );
  });

  it('a guardian still stamps a retention run on their own family', async () => {
    await assertSucceeds(
      setDoc(doc(as(PARENT), 'families', FAM), { retentionRanAt: serverTimestamp() }, { merge: true }),
    );
  });

  it('a guardian of another family reads nothing here', async () => {
    await assertFails(getDoc(doc(as(OTHER), 'families', FAM, 'children', CHILD)));
    await assertFails(
      setDoc(doc(as(OTHER), 'families', FAM, 'children', CHILD, 'appRules', 'x'), { blocked: true }),
    );
  });
});
