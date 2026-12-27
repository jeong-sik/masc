// The station commits before it replies. A tab can disappear between those
// events. Persist only opaque pending IDs and a per-origin key for matching
// a draft that the listener has entered again.
(() => {
  "use strict";

  const storeName = "pending";

  function open() {
    return new Promise((resolve, reject) => {
      const request = indexedDB.open("radio-request-receipts", 1);
      request.onupgradeneeded = () => request.result.createObjectStore(storeName);
      request.onerror = () => reject(request.error);
      request.onsuccess = () => resolve(request.result);
    });
  }

  async function update(key, edit) {
    const db = await open();
    try {
      return await new Promise((resolve, reject) => {
        // Read and write in one transaction across tabs. Only a completed
        // transaction may hand an ID to the network.
        const tx = db.transaction(storeName, "readwrite", { durability: "strict" });
        const rows = tx.objectStore(storeName);
        const read = rows.get(key);
        let result;
        tx.onabort = () => reject(tx.error ?? new Error("Request storage aborted"));
        tx.oncomplete = () => resolve(result);
        read.onsuccess = () => {
          try {
            result = edit(rows, read.result);
          } catch (error) {
            tx.abort();
            reject(error);
          }
        };
      });
    } finally {
      db.close();
    }
  }

  function getOrCreate(key, create) {
    return update(key, (rows, current) => {
      if (current !== undefined || !create) return current;
      const value = create();
      rows.add(value, key);
      return value;
    });
  }

  async function ticket(draft, create) {
    // Web Crypto is asynchronous, so generate outside the transaction and
    // use the key that actually won the first write, including in another tab.
    const candidate = create && await crypto.subtle.generateKey(
      { name: "HMAC", hash: "SHA-256" }, false, ["sign"],
    );
    const signer = await getOrCreate("signer", create && (() => candidate));
    if (signer === undefined) return null;
    const key = await crypto.subtle.sign("HMAC", signer, new TextEncoder().encode(draft));
    const id = await getOrCreate(key, create && newId);
    if (id === undefined) return null;
    if (typeof id !== "string" || !/^[a-f0-9]{32}$/.test(id)) throw new Error("Invalid pending request");
    return {
      id,
      release() {
        // A later explicit submission can already own this same draft when
        // a slow tab finally gets the earlier receipt.
        return update(key, (rows, current) => {
          if (current === id) rows.delete(key);
        });
      },
    };
  }

  function newId() {
    const bytes = crypto.getRandomValues(new Uint8Array(16));
    return Array.from(bytes, byte => byte.toString(16).padStart(2, "0")).join("");
  }

  window.RadioRequestReceipts = {
    reserve: draft => ticket(draft, true),
    lookup: draft => ticket(draft, false),
  };
})();
