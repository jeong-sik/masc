(** The signed request the bridge POSTs to masc's webhook intake
    ([/api/v1/lane-webhooks/<installation>/<binding>]), one rendering per
    protocol: [MascWebhookSender.build_request] of [bridge.py]. A pure
    function: the delivery id and the clock come in as arguments, so the
    same arguments give the same bytes. *)

type delivery_id = private string
(** The name a delivery carries, [sig-] and 16 hex digits in Python. *)

val delivery_id : string -> (delivery_id, string) result
(** One or more ASCII letters, digits, [-] and [_]. Every protocol's
    server check takes such a name (a [standard_v1] id may not hold a
    dot), and it needs no escaping in a header or a JSON string. *)

type meth = Post

type request = {
  meth : meth;
  headers : (string * string) list;
      (** In the order [build_request] put them in its dict, [Content-Type]
          first. Names are spelled as there; Python's [urllib] sent them
          capitalized ([Content-type], [X-masc-signature]), and HTTP names
          are case-insensitive. *)
  body : string;  (** ASCII JSON, signed as it is. *)
}

val github_event : string
(** ["masc.signal-trigger"]: [X-GitHub-Event] of a [github_v1] request.
    The server refuses a [github_v1] delivery that names no event. *)

val cloudevents_source : string
(** ["urn:masc:signal-triggers"] *)

val build :
  Signal_secret.t -> delivery_id:delivery_id -> now:Signal_time.t -> Signal_payload.t -> request
(** The request for the secret's protocol. [now] is the [time.time()] the
    timestamped protocols read: whole seconds truncated toward zero for
    [standard_v1], [stripe_v1] and [slack_v1], milliseconds for the
    [webhookTimestamp] that [linear_v1] adds when the payload has none.

    - [masc_v1]: [{"delivery_id": id, "payload": payload}], HMAC-SHA256
      hex of the body in [X-MASC-Signature: sha256=...].
    - [standard_v1]: the payload; [webhook-id], [webhook-timestamp] and
      [webhook-signature: v1,<base64 HMAC-SHA256 of "id.ts.body">].
    - [github_v1]: the payload; [X-Hub-Signature-256], [X-GitHub-Delivery],
      [X-GitHub-Event].
    - [stripe_v1]: the payload; [Stripe-Signature: t=ts,v1=<hex of "ts.body">].
    - [slack_v1]: the payload; [X-Slack-Request-Timestamp] and
      [X-Slack-Signature: v0=<hex of "v0:ts:body">].
    - [linear_v1]: the payload with [webhookTimestamp] last if it had none;
      [Linear-Signature] (hex) and [Linear-Delivery].
    - [vercel_v1]: [{"id": id, "type": "masc.signal", "payload": payload}],
      HMAC-SHA1 hex in [X-Vercel-Signature].
    - [hmac_sha256_v1]: the payload; [X-Signature-256: sha256=...] and
      [X-Delivery-Id].
    - [bearer_v1]: the payload; [Authorization: Bearer <token>] and
      [Idempotency-Key].
    - [cloudevents_v1] and [cloudevents_hmac_v1]: a structured CloudEvent
      [{"specversion": "1.0", "source", "id", "type": "masc.signal.<kind>",
      "data": payload, "time"}] as [application/cloudevents+json], with
      [Authorization: Bearer <token>] or [X-Signature-256: sha256=...].
      [time] is {!Signal_time.isoformat_utc} of [observed_at], so a retry of
      the same observation is the same bytes.

    Python added the [.<kind>] suffix and [time] only when [trigger_kind]
    and [observed_at] passed its checks; every {!Signal_kind.t} name and
    every {!Signal_time.t} passes them, so both are always there.

    {b Retries.} [now] reaches the bytes in two ways. The headers and
    signature of [standard_v1], [stripe_v1] and [slack_v1] carry it. The
    body of [linear_v1] carries it as [webhookTimestamp] when the payload
    has none. No other protocol reads [now].

    The server keeps the body of every delivery it can name. It names one
    by the delivery id the request carries: in a header, in the
    [masc_v1] and [vercel_v1] body, or as the CloudEvent [id]. A
    [stripe_v1] or [slack_v1] request carries none, so the server names it
    by a payload field [id] or [event_id] if there is one. A second
    delivery of the same name with other body bytes gets 409
    ([Lane_webhook_ingress_store.Conflicting_delivery]); the same bytes
    count as a redelivery.

    So a retry keeps the delivery id and the payload, and:
    - [linear_v1] reuses the request it first built (the same [now]),
      unless the payload has its own [webhookTimestamp]. A [now] read
      again changes the body. With a timestamp tolerance on the
      connection, a retry later than the tolerance cannot be accepted:
      the old [webhookTimestamp] is outside the window, and a new one
      changes the body.
    - [standard_v1], [stripe_v1] and [slack_v1] build again with a new
      [now]: the body stays the same, and the old timestamp would fall
      outside the server's tolerance.
    - Every other protocol gives the same bytes for any [now]. *)
