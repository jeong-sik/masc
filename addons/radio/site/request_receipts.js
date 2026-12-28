// The station commits before it replies. A tab can disappear between those
// events. A reservation, the inbox entry and the ID that goes over the wire
// must agree even if the tab closes before it sees the response.
(() => {
  "use strict";

  const storeName = "pending";
  const inbox = "inbox";
  const version = 2;
  const ordinaryHttp = location.protocol === "http:" && !window.isSecureContext;
  const httpKeyBytes = 32;

  function open() {
    return new Promise((resolve, reject) => {
      const request = indexedDB.open("radio-request-receipts", version);
      request.onupgradeneeded = event => {
        const db = request.result;
        if (event.oldVersion === 0) db.createObjectStore(storeName);
        db.createObjectStore(inbox, { autoIncrement: true }).createIndex("channel", "channel");
      };
      request.onerror = () => reject(request.error);
      request.onsuccess = () => {
        request.result.onversionchange = () => request.result.close();
        resolve(request.result);
      };
    });
  }

  async function transaction(write, begin) {
    const db = await open();
    try {
      return await new Promise((resolve, reject) => {
        const stores = [storeName, inbox];
        const tx = write ? db.transaction(stores, "readwrite", { durability: "strict" })
          : db.transaction(stores, "readonly");
        let result;
        tx.onabort = () => reject(tx.error ?? new Error("Request storage aborted"));
        tx.oncomplete = () => resolve(result);
        begin(tx, value => { result = value; });
      });
    } finally {
      db.close();
    }
  }

  function access(key, edit) {
    return transaction(Boolean(edit), (tx, done) => {
      const rows = tx.objectStore(storeName);
      const read = rows.get(key);
      read.onsuccess = () => {
        try {
          done(edit ? edit(rows, read.result) : read.result);
        } catch {
          tx.abort();
        }
      };
    });
  }

  function getOrCreate(key, create) {
    return access(key, (rows, current) => {
      if (current !== undefined) return current;
      const value = create();
      rows.add(value, key);
      return value;
    });
  }

  async function signerForSubmission() {
    const existing = await access("signer");
    if (existing !== undefined) return existing;
    // At an ordinary HTTP origin the browser exposes random bytes but
    // no SubtleCrypto. Keep that key with this origin's pending IDs.
    if (ordinaryHttp) {
      return getOrCreate("signer", () => crypto.getRandomValues(new Uint8Array(httpKeyBytes)));
    }
    // Web Crypto is asynchronous, so generate outside the transaction and
    // use the key that actually won the first write, including in another tab.
    const candidate = await crypto.subtle.generateKey(
      { name: "HMAC", hash: "SHA-256" }, false, ["sign"],
    );
    return getOrCreate("signer", () => candidate);
  }

  async function draftKey(signer, draft) {
    const bytes = new TextEncoder().encode(draft);
    if (!ordinaryHttp) return crypto.subtle.sign("HMAC", signer, bytes);
    if (!(signer instanceof Uint8Array) || signer.length !== httpKeyBytes) {
      throw new Error("Invalid request key");
    }
    const { sha256 } = await import("./sha256.mjs");
    return sha256.hmac.arrayBuffer(signer, bytes);
  }

  const channelKey = (signer, channel) => draftKey(signer, JSON.stringify(["channel", channel]));

  async function ticket(draft, channel) {
    const create = channel !== undefined;
    const signer = await (create ? signerForSubmission() : access("signer"));
    if (signer === undefined) return null;
    const key = await draftKey(signer, draft);
    const scope = create && await channelKey(signer, channel);
    const id = await access(key, create && ((rows, current) => {
      if (current !== undefined) return current;
      const value = newId();
      rows.add(value, key);
      // No name, song, note or channel text goes into browser storage.
      rows.transaction.objectStore(inbox).add({ channel: scope, id: value, at: Date.now() });
      return value;
    }));
    if (id === undefined) return null;
    if (typeof id !== "string" || !/^[a-f0-9]{32}$/.test(id)) throw new Error("Invalid pending request");
    return {
      id,
      release() {
        // A later explicit submission can already own this same draft when
        // a slow tab finally gets the earlier receipt.
        return access(key, (rows, current) => {
          if (current === id) rows.delete(key);
        });
      },
    };
  }

  async function page(channel, offset, size) {
    const signer = await access("signer");
    if (signer === undefined) return { total: 0, entries: [] };
    const scope = await channelKey(signer, channel);
    return transaction(false, (tx, done) => {
      const index = tx.objectStore(inbox).index("channel");
      const count = index.count(scope);
      const read = index.openCursor(scope, "prev");
      const entries = [];
      let skip = offset;
      read.onsuccess = () => {
        const cursor = read.result;
        if (cursor && skip) {
          cursor.advance(skip);
          skip = 0;
          return;
        }
        if (cursor) entries.push(cursor.value);
        if (cursor && entries.length < size) cursor.continue();
        else done({ total: count.result, entries });
      };
    });
  }

  // Forget history only. An unresolved draft still needs its own ID to retry
  // without submitting twice. Finishing an old retry never restores history.
  async function clear(channel) {
    const signer = await access("signer");
    if (signer === undefined) return;
    const scope = await channelKey(signer, channel);
    return transaction(true, tx => {
      const store = tx.objectStore(inbox);
      const read = store.index("channel").openKeyCursor(scope);
      read.onsuccess = () => {
        const cursor = read.result;
        if (!cursor) return;
        store.delete(cursor.primaryKey);
        cursor.continue();
      };
    });
  }

  function newId() {
    const bytes = crypto.getRandomValues(new Uint8Array(16));
    return Array.from(bytes, byte => byte.toString(16).padStart(2, "0")).join("");
  }

  window.RadioRequestReceipts = {
    reserve: ticket,
    lookup: draft => ticket(draft),
    page, clear,
  };
})();
