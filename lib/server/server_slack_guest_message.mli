(** One claimed message of a Keeper's Slack guest inbox, from the claim to
    the row that closes it (RFC a-keeper-answers-its-slack-guests §3.2
    「한 말의 처리 순서」, §3.6).

    {!process} judges the guest again, runs one walk as the host Keeper, the
    one a patch names for its guests or else the guest walk
    ({!Keeper_slack_guest_walk}), judges again, redacts the answer, writes
    [answering], sends the answer to the thread with the app that received
    the message, appends the exchange to the guest conversation and writes
    [answered]. Every walk failure maps to one row in one exhaustive match.

    Every way out leaves a row for the message. Before [answering]:
    {!Keeper_slack_guest_inbox.close_before_answer} when the runner leaves
    without one or is cancelled, and [failed] ([Executor_raised]) when it
    raises, so a message that raises each time is not walked again ahead of
    each newer message. An exception raised while the fiber is cancelled is
    a cancellation: Eio keeps a fiber's own exception over [Cancelled], so
    a walk stopped at shutdown may raise something else. After [answering],
    or when the table has the message as [answering] though this runner
    never sent, its append having reported a failure: [failed]
    ([Exit_after_answering]). The exit row is written under
    [Eio.Cancel.protect].

    What the guest is told is a {!Server_slack_guest_notice.t}, and goes out
    only once the row that closes the message is durable, so a message that
    runs again is never told twice. A cancelled runner tells nothing. *)

module Line = Keeper_slack_guest_inbox_line
module Conversation = Keeper_slack_guest_conversation

(** What judging the guest again says (§3.2 steps 2 and 4). *)
type recheck =
  | Still_admitted  (** The Keeper still answers this Slack person here. *)
  | Refused of
      { notice : Server_slack_guest_notice.t option
            (** What the sender gate tells such a writer on the turn path
                ({!Server_slack_guest_notice.turned_away}). *)
      ; detail : string  (** Why, for the log only. *)
      }
  | Undecided of string
      (** Nothing could be judged now: the message goes back unless the
          walk acted. The inbox has one cause for that, [Zone_uncertain];
          the string says what could not be read, for the log. *)

(** The Keeper a guest walk answers as: who it is, the route its turns enter
    on, and its instructions. *)
type host =
  { host : Keeper_turn_driver.guest_host
  ; runtime_id : string
  ; persona : string  (** {!Keeper_unified_prompt.effective_instructions}. *)
  }

(** Why no host could be named for the Keeper. *)
type host_failure =
  | Host_undecided of string
      (** The authorization zone is uncertain: the message goes back. *)
  | No_guest_host of string
      (** No registered Keeper of that name, an owner who is disabled, or no
          runtime assigned: a runtime refusal, so the guest is told the
          Keeper cannot answer now. *)
  | Persona_unreadable of string
      (** The Keeper's meta or profile could not be read. *)

(** One walk as the runner sees it. The answer is the walk's
    {!Keeper_slack_guest_walk.answer}, never blank in production. *)
type walk_run =
  { answer : (string, Keeper_slack_guest_walk.failure) result
  ; stopped_at : Conversation.bad_row option
  ; cleanup : (unit, Keeper_slack_guest_walk.cleanup_failure) result
  }

(** One run of the walk a patch names for a Keeper's guests (RFC
    a-patch-cable-runs-a-named-keeper-walk §3.9). *)
type patch_run =
  { answer : (string, string) result
      (** The answer its review passed, or why there is none, for the log
          only. *)
  ; stopped_at : Conversation.bad_row option
  }

type patch_walk = Line.received -> guest:Conversation.turn -> patch_run

(** What a message needs outside the inbox and the conversation. The
    runner's [start] gives the real ones; a test gives fakes. *)
type deps =
  { recheck : Line.received -> recheck
  ; patch_walk : engine_name:string -> (patch_walk option, string) result
        (** The walk the enabled patches name for this operator Keeper's
            guests, asked for each message. With one, its run answers in
            place of [walk]: a run without an answer is [failed]
            ([Walk_failed]) and the guest is told the Keeper cannot answer.
            [None] when no patch names one, and [walk] answers. [Error] when
            the patches do not say: the message is closed as a run without
            an answer is. Not asked for a person's Keeper. *)
  ; resolve_host : engine_name:string -> (host, host_failure) result
  ; walk :
      host:host -> key:Conversation.key -> guest:Conversation.turn -> walk_id:string -> walk_run
  ; send :
      authorize:(app_workspace:string -> bool)
      -> keeper_name:string
      -> channel_id:string
      -> thread_ts:string
      -> text:Keeper_chat_slack.Guest_reply.text
      -> (string, Server_slack_in_process_gateway.reply_failure) result
        (** Calls [authorize] after the durable answering record and again
            before each network attempt. Posts to the thread for everyone in it: the [ts] of the posted
            message, or a failure. A refusal on recheck can send the gate's
            notice. A definite failure can send a generic private notice.
            An unconfirmed post receives no further message. *)
  ; send_ephemeral :
      authorize:(app_workspace:string -> bool)
      -> keeper_name:string
      -> channel_id:string
      -> user_id:string
      -> thread_ts:string option
      -> text:string
      -> (unit, Server_slack_in_process_gateway.reply_failure) result
        (** Posts what only [user_id] sees
            ({!Server_slack_in_process_gateway.send_ephemeral}). *)
  }

(** Tells the guest who wrote [received] a notice, as the sender gate tells a
    writer: in a channel thread an ephemeral only they see (to the channel
    for the message that starts its thread, since Slack shows an ephemeral
    in a thread only once the thread has a reply); in a direct message a
    reply in the message's thread, which nobody else reads. A notice not
    sent, or a send that raised, is logged with [engine_name]; only
    [Eio.Cancel.Cancelled] is raised again. *)
val tell : deps -> engine_name:string -> Line.received -> Server_slack_guest_notice.t -> unit

(** Runs the message [claimed] from [inbox] to the row that closes it, the
    conversations under [base_path]. Returns once a closing row is written,
    or the failure to write one is logged with [engine_name]. On a
    cancellation, and on an exception raised while the fiber is cancelled
    (logged), it writes the exit row and raises [Eio.Cancel.Cancelled]. On
    any other exception it writes the exit row and raises that exception
    again. *)
val process
  :  deps
  -> base_path:string
  -> Keeper_slack_guest_inbox.t
  -> engine_name:string
  -> Keeper_slack_guest_inbox.claimed
  -> unit
