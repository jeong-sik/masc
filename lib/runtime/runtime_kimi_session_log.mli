(** Compactions and the ending of one [kimi acp] prompt, read from the host's
    session record.

    [kimi acp] (Kimi Code 2.7.3) compacts a session on its own when the
    context reaches the share of the window set in its settings. Over ACP it
    says so only as message text, and it sends one [usage_update] per prompt,
    after the prompt's response. A prompt that compacted and then grew past the
    count the previous prompt ended at shows no drop in that count. On
    2026-11-27 a Keeper's session compacted at 01:51 KST, its prompt ended at
    02:07, and the settlement kept the 34 held entries, so the next prompt
    would send only what had changed against a session that held a summary.

    The host writes every event of a session to
    [<home>/sessions/<workspace directory>/<session id>/agents/main/wire.jsonl]:
    one JSON record per line, appended in order. The first record is a
    [metadata] record carrying the format's [protocol_version]. Each compaction
    writes [full_compaction.begin] when it starts, [context.apply_compaction]
    when the summary replaces the context, and [full_compaction.complete].
    [read_prompt] counts only main-agent applications after {!mark}. An
    incomplete sequence still calls for resending held input. The apply
    record can arrive during the next prompt. The reader includes it
    because the prompt can already have sent input against the old context.
    The returned mark
    advances to the end of the last complete line in the same file.

    The format is the host's own and has no published schema. This module
    requires the [protocol_version] it was checked against and reports
    anything else as an {!error}. Duplicate JSON keys are ambiguous and
    cannot supply evidence. *)

type error =
  | Home_unavailable
      (** [KIMI_CODE_HOME] is set to a relative path, or it is unset or empty
          and [HOME] is not an absolute path. *)
  | Session_id_invalid of string
      (** The id could name something other than one directory entry. *)
  | Session_record_not_found of
      { searched : string
      ; session_id : string
      }
  | Session_record_ambiguous of
      { session_id : string
      ; paths : string list
      }  (** More than one workspace directory holds the session. *)
  | Read_failed of
      { path : string
      ; detail : string
      }
  | Record_replaced of { path : string }
      (** The path now opens a different file from the one marked. *)
  | Record_shrank of
      { path : string
      ; marked_at : int
      ; size : int
      }  (** The file is shorter than it was when the prompt was sent. *)
  | Slice_too_large of { bytes : int }
  | Unsupported_protocol of
      { path : string
      ; found : string option
      ; supported : string
      }  (** The first record is not [metadata] with the checked version. *)
  | Malformed_record of
      { byte_offset : int
      ; detail : string
      }

val error_to_string : error -> string

(** The directory that holds the host's sessions. *)
type root

(** The [sessions] of the host's folder ({!Runtime_acp_home.folder}).
    [env] is the [KEY=value] array the host was started with. *)
val root_of_environment : string array -> (root, error) result

val root_directory : root -> string

(** The opened file's identity and the prompt's starting byte offset. *)
type mark

(** [mark root ~session_id] finds the session's record, checks its
    [protocol_version] and records its identity and length from the same
    open file. Call it before [session/prompt] is sent. *)
val mark : root -> session_id:string -> (mark, error) result

(** Before the next [session/prompt], mark the current end of the same file
    for the prompt's result. Preserve the offset for uncounted compactions
    and any submission still missing a start. Unclosed starts remain
    outstanding even after an intervening numbered prompt has ended.
    A [turn.ended] without a new [turn.prompt] cannot settle this prompt. *)
val mark_next_prompt : mark -> (mark, error) result

(** Associate this mark with one outgoing ACP submission. Pass [Some text]
    only for a single text block. The mark holds a digest, never the body.
    Call after {!mark} or {!mark_next_prompt}, before sending the RPC.
    Indistinguishable starts after this mark cannot establish a result
    even if both eventually end. A start with an incomparable input may
    leave an unidentified submission pending across later calls. *)
val expect_prompt : mark -> text:string option -> mark

(** False when further records cannot settle this submission. In
    particular, overlapping unnumbered starts need no extra polling. *)
val can_still_end : mark -> bool

(** Only the named, non-retryable quota error on a provider 429 establishes
    that the plan is spent. The host supplies no reset in these fields. *)
type quota_evidence =
  | Non_retryable_quota
  | No_quota_evidence

type turn_failure = private
  { code : string  (** The host's own code, such as [provider.api_error]. *)
  ; message : string
  ; status : int option  (** [error.details.statusCode] when recorded. *)
  ; quota_evidence : quota_evidence
  }

(** How the host ended a prompt, from its [turn.ended] record.

    Over ACP a prompt the host could not run still answers
    [{"stopReason":"end_turn"}], with no error and no message. On 2026-11-27
    the account's weekly usage limit was reached and every [kimi acp] prompt
    came back that way; the host wrote the cause only here, as
    [{"reason":"failed","error":{"code":"provider.api_error","message":
    "You've reached your weekly (7-day) usage limit. ..."}}]. It wrote the
    record 100 ms to 1 s after the answer (#55292). *)
type turn_end =
  | Turn_completed
  | Turn_cancelled
  | Turn_failed of turn_failure

(** Evidence about the main agent's context since the mark. A start, a
    completion without an observed application, or a missing agent ID can
    invalidate held inputs without proving a replacement. A completion
    following an observed application adds no evidence even across marks. *)
type compactions =
  | No_compactions
  | Unconfirmed
  | Applied of int  (** Number of main-agent [context.apply_compaction] rows. *)

(** Combine disjoint journal slices. A confirmed application remains
    confirmed across an inconclusive read. *)
val combine_compactions : compactions -> compactions -> compactions

type prompt_record =
  { starts : int
      (** Complete [turn.prompt] rows in this slice, including those left
          uncounted by earlier calls. Only a fresh start can supply an ending. *)
  ; compactions : compactions
  ; turn_end : turn_end option
      (** The [turn.ended] record of the last prompt that started after the
          mark ([turn.prompt]). Only an explicit [agentId] of [main] can
          own the submission. An unidentified start still participates in
          overlap checks. A numbered start accepts only the same [turnId]
          and [agentId]. An unrelated end leaves that start pending.
          A matching numbered end takes precedence over an unnumbered
          start in the same agent. A missing agent ID cannot distinguish
          overlapping starts or establish a match to a named agent.
          An unnumbered start overlapping any other start of that agent
          cannot establish a result. *)
  }

(** [read_prompt mark] reads the records written after [mark] and returns
    what they say about the prompt. At the first new start it also checks
    the prefix for unclosed turns, without counting old events. A malformed
    prefix or one larger than the slice limit leaves unnumbered results
    unassigned. Valid starts on either side of a malformed history row
    still count towards duplicate keys. Keep the returned mark for the
    next read. Its offset is
    the end of the last whole record read. A prompt still waiting for its
    ending continues across reads from that mark. A different opened file returns
    {!Record_replaced}. Only records ending in a newline
    count: a record the host is still writing is left out and read from the
    next mark. A record that was half written at [mark] belongs to earlier
    activity and is skipped. A [turn.ended] record with a reason other than
    [completed], [cancelled] or [failed], or a [failed] one without
    [error.code] and [error.message], is a {!Malformed_record}.

    It reads and decodes on the calling domain, up to the whole record at the
    first new start, so a server calls it from the pool. *)
val read_prompt : mark -> (prompt_record * mark, error) result
