/* The listener may read the current channel and prepare a draft. Sending it
   is a separate gesture on the station's ordinary request form. */
(function () {
  "use strict";

  const object = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
  const plain = (value, max) => typeof value === "string" && [...value].length <= max &&
    !/[\p{C}]/u.test(value);
  const invalid = { status: "invalid_arguments" };

  async function context(channel, signal) {
    try {
      const reply = await fetch("/live/context?ch=" + encodeURIComponent(channel), {
        signal, credentials: "same-origin", cache: "no-store",
      });
      if (!reply.ok) return { status: "station_unavailable" };
      const facts = await reply.json();
      if (signal.aborted || facts?.channel !== channel) return { status: "channel_changed" };
      return { facts };
    } catch {
      return { status: "station_unavailable" };
    }
  }

  function listener({ channel, signal, onContext, onDraft, send, onUsage, onError }) {
    const pending = new Map();
    const completed = new Set();
    let lastDraft = 0;
    let sequence = 0;

    async function execute(call, order) {
      let args;
      try {
        args = JSON.parse(call.arguments);
      } catch {
        return invalid;
      }
      if (!object(args)) return invalid;
      switch (call.name) {
        case "radio_air":
          if (Object.keys(args).length) return invalid;
          break;
        case "radio_request_draft":
          if (Object.keys(args).length !== 2 || !plain(args.query, 160) || !plain(args.note, 240) ||
              !(args.query.trim() || args.note.trim())) return invalid;
          break;
        default: return { status: "unknown_tool" };
      }
      const result = await context(channel, signal);
      if (signal.aborted) return { status: "channel_changed" };
      if (!result.facts) return result;
      const { facts } = result;
      onContext(facts);
      if (call.name === "radio_air") return facts;
      if (facts.requests_open !== true) return { status: "requests_closed" };
      if (order < lastDraft) return { status: "superseded" };
      lastDraft = order;
      const query = args.query.trim();
      onDraft({ channel, query, note: args.note.trim() });
      return { status: "draft_only", needs_song: !query, submitted: false };
    }

    async function finish(batch) {
      for (const call of batch.calls.values()) {
        const output = await execute(call, batch.order);
        if (signal.aborted) return;
        send({ type: "response.item.create", item: {
          type: "function_call_output", call_id: call.call_id, output: JSON.stringify(output),
        } });
      }
      if (batch.calls.size && !signal.aborted) send({ type: "response.create" });
    }

    // Each nested response, including a continuation, has its own completed
    // output items. The final response snapshot omits those items.
    return function receive({ delegation_id: key, event }) {
      if (!key || !event || signal.aborted) return;
      const id = event.response?.id;
      if (event.type === "response.created") {
        if (id && !completed.has(id) && pending.get(key)?.id !== id) {
          pending.set(key, { id, order: ++sequence, calls: new Map() });
        }
        return;
      }
      const batch = pending.get(key);
      if (!batch) return;
      if (event.type === "response.output_item.done") {
        const item = event.item;
        if (item?.type === "function_call" && item.call_id && item.status !== "incomplete") {
          batch.calls.set(item.call_id, item);
        }
        return;
      }
      if (id !== batch.id) return;
      switch (event.type) {
        case "response.completed":
          pending.delete(key);
          completed.add(id);
          onUsage(event.response.usage);
          void finish(batch).catch(onError);
          break;
        case "response.cancelled":
        case "response.failed":
        case "response.incomplete":
          pending.delete(key);
          completed.add(id);
          if (event.type !== "response.cancelled") onError();
          break;
      }
    };
  }

  window.RadioLiveTools = { listener, context };
})();
