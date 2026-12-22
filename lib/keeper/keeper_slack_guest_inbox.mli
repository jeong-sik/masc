(** A Keeper's Slack guest inbox and the table kept in step with it (RFC
    a-keeper-answers-its-slack-guests §3.2).

    The inbox is [<keepers runtime dir>/<engine_name>/slack-guests/inbox.jsonl],
    one {!Keeper_slack_guest_inbox_line} per row, as {!Keeper_slack_guest_inbox_wire} writes it. It is the durable record of
    the guest messages the gateway told Slack it received: what each guest
    said, who took it, and how it ended.

    A process holds one {!t} per inbox: every {!load} of the same file gives
    the same value, so the gateway's [received] rows and a runner's claims
    meet in one table. The first load reads the whole file and builds a
    {!Keeper_slack_guest_inbox_table}. After that every write appends its
    rows durably and then puts them into the table, both under one lock, so
    claims, order, the server start and thread joining read a table equal to
    the file, never a tail window of it. An append names the byte the table
    believes the file ends at. When the file ends elsewhere, rows were
    written behind the table: nothing is written, the whole file is read
    again, and the write decides once more on it. After any other failed
    append the next write reads the whole file again first. *)

module Line = Keeper_slack_guest_inbox_line
module Table = Keeper_slack_guest_inbox_table
module Wire = Keeper_slack_guest_inbox_wire

val path : base_path:string -> engine_name:string -> string

(** Why an append did not finish. *)
type write_failure =
  | Append_failed of
      { error : Fs_compat.private_jsonl_append_error
          (** [End_offset_mismatch]: the file still did not end where the
              table believed after it was read again once. *)
      ; cleanup_failure : Fs_compat.private_jsonl_operation_failure option
      }
  | Io_failed of string
      (** Fs_compat raised [Unix_error] or [Sys_error] before it wrote. *)

(** Why a row stopped a read of the whole file. *)
type row_problem =
  | Undecodable_row of Wire.decode_error
  | Refused_row of Table.apply_error
      (** It decodes, but does not follow the rows before it. *)

type error =
  | Invalid_engine_name of string
  | Read_failed of
      { path : string
      ; detail : string
      }
  | Bad_row of
      { path : string
      ; offset : int  (** The byte of the file where the row starts. *)
      ; problem : row_problem
      }
  | Write_failed of
      { path : string
      ; failure : write_failure
      }
  | Refused of Table.apply_error
      (** The table refused the row a write asked for; nothing was written. *)
  | Stale_claim of Table.stale_claim
      (** The write's claim does not hold the message; nothing was written. *)
  | Unwritable_row of
      { kind : Line.kind
      ; error : Wire.decode_error
      }
      (** The row does not read back, so written it would stop the next
          load; nothing was written. *)
  | Start_refused of Table.restart_refusal
      (** {!on_start} with a run id the inbox has seen; nothing was written. *)

val error_to_string : error -> string

type t

(** The process's one value for the inbox at this path, any spelling of it.
    The first load reads the whole inbox. A missing file is an empty inbox.
    A row that does not decode, or that the transition matrix refuses, is
    {!Bad_row}: the inbox does not load, and the next load reads the file
    again. A final fragment without a line break is an append a crash cut
    short; it is no row, and the next append cuts it. *)
val load : base_path:string -> engine_name:string -> (t, error) result

type receipt =
  | Received_new
  | Duplicate  (** The inbox already has a [received] row for the event. *)

(** Writes the [received] row unless the table has the event. *)
val receive : t -> Line.received -> (receipt, error) result

(** A [claimed] row: the message, the run that wrote it, and the row's
    place. Every later write about the message takes it. *)
type claim = Table.Claim.t

type claimed =
  { claim : claim
  ; received : Line.received
  }

(** Writes [claimed] for {!Table.next_claim} and gives the message with its
    claim. [None] writes nothing. When the append fails but its row reached
    the file anyway, the next write gives the claim back as [released]
    (exit_without_state), since no executor holds it. *)
val claim_next : t -> Line.Run_id.t -> (claimed option, error) result

(** Each writes its row only while [claim] holds the message
    ({!Stale_claim} otherwise), and only when the matrix allows it
    ({!Refused} otherwise). *)

val mark_acting : t -> claim -> (unit, error) result
val answering : t -> claim -> text:string -> (unit, error) result
val answered : t -> claim -> reply_ts:Line.Ts.t -> (unit, error) result
val fail : t -> claim -> Line.Executor_failure.t -> (unit, error) result

(** What {!close_before_answer} found and wrote. *)
type closed =
  | Put_back
      (** [released]: the Keeper's next guest message or the next start
          lets it be taken again. *)
  | Closed_after_acting
      (** [failed]: the walk acted, so the message never runs again. The
          caller tells the guest the Keeper cannot answer now. *)
  | Already_answering
      (** Nothing written: the message is [answering]. A caller that never
          got to send learns here that its [answering] append reported a
          failure, yet the row landed. Only {!fail} closes it now. *)

(** Stops a claimed message before [answering] (§3.2 step 4 and the exit
    rule): [released] with [cause] when the message has no [acting] row,
    [failed] with [After_acting cause] when it has one, nothing when it is
    [answering]. The choice is made under the lock from the table. *)
val close_before_answer
  :  t
  -> claim
  -> Line.Before_answer_cause.t
  -> (closed, error) result

(** What a server start of one run finds (§3.2 「서버가 켜지면」), each in
    received order. *)
type restart_plan =
  { rerunnable : Line.Event_id.t list  (** Left for the next claims. *)
  ; notify : Line.received list
        (** Closed as [Restart_after_acting]; the caller tells each guest
            that the Keeper cannot answer now, through [app] in that
            conversation. *)
  ; closed_silently : Line.Event_id.t list  (** Closed as [Restart_while_answering]. *)
  }

(** Writes the [failed] rows of {!Table.restart} in one append, all or
    none. Call it when the server starts, before the run's first claim,
    with {!Line.Run_id.fresh}. A run id a [claimed] row names is
    {!Start_refused}. *)
val on_start : t -> Line.Run_id.t -> (restart_plan, error) result

(** A guest's [received] row named this thread (§3.1). Reads the table
    without the lock. *)
val joined_thread
  :  t
  -> grant_id:Authz_types.Slack_guest_grant_id.t
  -> team_id:Authz_types.Slack_team_id.t
  -> channel_id:Authz_types.Slack_channel_id.t
  -> thread_ts:string
  -> bool

(** The table as the last write left it. *)
val table : t -> Table.t
