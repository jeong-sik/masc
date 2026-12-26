(* The messages between the masc server and one Keeper process.

   Both ends compare a digest ({!Keeper_process_wire_digest}) before the first
   message, so two builds that disagree never decode each other's frames. Every
   value whose type is declared elsewhere crosses in the JSON its own durable
   store writes, and the receiver parses it with that store's decoder. The digest
   covers this file and the files of those decoders, which the dune rule beside
   it lists: a new nested value adds its file there. *)

(** A request the server sent; the answer names it. *)
type request_id = int [@@deriving yojson]

(** Names one call for good. [run] is the execution run whose journal holds the
    call and [call] is its place there, so the next process of the Keeper names
    the same call the same. A call that no journal holds is asked by one process
    alone, which gives [run] a name of its own. *)
type call_id =
  { run : string
  ; call : string
  }
[@@deriving yojson]

(** Numbers what one process reads. *)
type read_id = int [@@deriving yojson]

type stimulus_outcome =
  | Stimulus_queued
  | Stimulus_already_present
  | Stimulus_shutdown_reserved of string
  | Stimulus_storage_error of string
  | Stimulus_already_retired
  | Stimulus_receipt_unavailable of string
  | Stimulus_identity_conflict of string
[@@deriving yojson]

(** Why a stimulus the queue already knows may be admitted. *)
type stimulus_admission =
  | Any  (** Unless it waits in the queue now. *)
  | Never_delivered_since of float  (** Unless a turn has had it since then. *)
  | Board_event of string  (** Unless a turn has had this Board event. *)
  | External_decision
      (** The same identity with another content is a conflict, not a repeat. *)
  | Verdict  (** Unless a turn has had the verdict. *)
[@@deriving yojson]

(** {1 Commands to the Keeper's Owner}

    Ids and tokens cross in the text their modules parse. *)

type interrupt_target =
  | Turn of string  (** Its interrupt token. *)
  | Operation of string
[@@deriving yojson]

type meta_command =
  | Pause of
      { reason : Yojson.Safe.t
      ; updated_at : string
      }
  | Resume of { updated_at : string }
  | Reset_latch of { updated_at : string }
  | Set_current_task of
      { task_id : string option
      ; updated_at : string
      }
[@@deriving yojson]

type owner_command =
  | Submit_operation of
      { operation_id : string
      ; source : Yojson.Safe.t
      ; input : Yojson.Safe.t
      }
  | Submit_interactive_operation of
      { operation_id : string
      ; source : Yojson.Safe.t
      ; input : Yojson.Safe.t
      ; control_token : string
      ; target : interrupt_target option
      }
  | Edit_queued_operation of
      { operation_id : string
      ; input : Yojson.Safe.t
      }
  | Move_queued_operation_to_end of { operation_id : string }
  | Cancel_queued_operation of { operation_id : string }
  | Retry_direct_preparation of
      { operation_id : string
      ; expected_revision : int64
      ; execution_digest : string
      }
  | Run_next_operation of
      { operation_id : string
      ; priority_predecessors : string list
      ; interrupt_token : string option
      }
  | Pause_observed_turn of { interrupt_token : string }
  | Pause_running_operation of
      { operation_id : string
      ; expected_control_token : string option
      }
  | Interrupt_current_turn
  | Take_tool_results
  | Wake_operation_drain
  | Apply_meta of meta_command
[@@deriving yojson]

type interrupt_result =
  | Signalled
  | Interrupt_failed of string
  | Not_current of string option  (** The operation that runs. *)
  | Settling
  | Maintenance_running
  | Held_by_autonomous_turn
[@@deriving yojson]

type interactive_outcome =
  | Applied
  | Stale_control
  | Paused
  | Replayed
[@@deriving yojson]

type interactive_receipt =
  { outcome : interactive_outcome
  ; chat_control_token : string
  ; interrupt : interrupt_result option
  ; resumed : bool
  }
[@@deriving yojson]

type run_next_result =
  | Run_next_paused
  | Run_next_applied of
      { signalled : bool
      ; interrupt_error : string option
      }
[@@deriving yojson]

type pause_result =
  | Interrupt_result of interrupt_result
  | Pending_admission_paused
[@@deriving yojson]

type current_turn_interrupt =
  | Turn_signalled of { turn_id : int }
  | No_turn_in_flight
  | Turn_not_signalled of
      { turn_id : int option
      ; detail : string
      }
[@@deriving yojson]

(** An operation is not in an answer: the server reads it from the Keeper's
    operation store. *)
type owner_answer =
  | Submitted of
      { existing : bool
      ; queued_count : int
      ; interactive : interactive_receipt option
      }
  | Operation_changed
  | Next_operation of run_next_result
  | Paused_turn of
      { result : pause_result
      ; control_token : string
      }
  | Current_turn of current_turn_interrupt
  | Tool_results_taken of { failure : string option }
  | Drain_woken
  | Meta_changed of { removed : bool }
[@@deriving yojson]

type store_error =
  | Invalid_input of string
  | Unknown_operation of string
  | Not_queued of string
  | Not_running of string
  | Idempotency_conflict of string
  | Store_unavailable of string
  | Integrity_error of string
  | Native_call_unsettled
[@@deriving yojson]

type owner_refusal =
  | Operation_rejected of store_error
  | Owner_store_unavailable of string
  | Owner_store_fenced of string
  | Owner_ending  (** The process is on its way out. *)
  | Not_taken of string
[@@deriving yojson]

type owner_outcome =
  | Done of owner_answer
  | Refused of owner_refusal
[@@deriving yojson]

type result_projection =
  | Store_above of int
  | Inline_up_to of int
[@@deriving yojson]

type gate_grant =
  { approval_id : string
  ; channel : Yojson.Safe.t
  }
[@@deriving yojson]

(** What an approval that the call asks for is recorded with. *)
type gate_context =
  { turn_id : int option
  ; origin : Yojson.Safe.t
  ; snapshot : Yojson.Safe.t
  }
[@@deriving yojson]

(** What the server does for a Keeper process. The Keeper is the one the
    connection belongs to, so a call never names it. *)
type tool_call =
  { descriptor_id : string
  ; args : Yojson.Safe.t
  ; turn_ref : string option
  ; continuation_channel : Yojson.Safe.t option
  ; result_projection : result_projection
  ; gate_context : gate_context option
  ; gate_grant : gate_grant option
  }
[@@deriving yojson]

type server_call =
  | Keeper_tool of tool_call
  | Spend_approval of Yojson.Safe.t
      (** The one question to the approval queue that is not harmless to ask twice. *)
  | Take_late_approval of Yojson.Safe.t
      (** The answer a person gave after the wait about the same call was over.
          It is a {!late_answer} or null, and it is given out once. *)
[@@deriving yojson]

type decision =
  | Approve
  | Deny
[@@deriving yojson]

type late_answer =
  { decision : decision
  ; reviewer : Yojson.Safe.t option
  }
[@@deriving yojson]

(** A person's answer to a question that a Tool call of a chat turn asks. *)
type answer =
  { tool_call_id : string
  ; approval_id : string
  ; decision : decision
  ; reviewer : Yojson.Safe.t option
  }
[@@deriving yojson]

type question_settlement =
  | Settled
  | Reviewer_unauthorized
  | Review_pending
  | Claim_lost
  | Question_obsolete
  | No_waiter
[@@deriving yojson]

type call_answer =
  | Answered of Yojson.Safe.t
  | Call_refused of string  (** Nothing ran. *)
  | Outcome_unknown
      (** The server that started the call stopped before it recorded an end.
          Whether the effect happened is not known, and it is not run again. *)
[@@deriving yojson]

(** What a Keeper reads of the Board outside a tool call. Reading twice does no
    harm, so no record is kept of it. *)
type board_read =
  | Own_recent_posts
  | Post of string
  | Post_for_evidence of string
  | Comments of string
  | Posts_after of
      { updated_at : float
      ; post_id : string option
      }
  | Newest_post
  | Sources_readable
[@@deriving yojson]

type board_error =
  | Invalid_id of string
  | Post_not_found of string
  | Comment_not_found of string
  | Io_error of string
  | Validation_error of string
  | Already_voted of string
  | Already_exists of string
  | Unauthorized of string
  | Recipient_lookup_failed of string
[@@deriving yojson]

type board_read_error =
  | Read_invalid_id of string
  | Read_post_not_found of string
  | Read_comment_not_found of string
  | Read_source_unavailable of board_error
[@@deriving yojson]

type board_answer =
  | Posts of Yojson.Safe.t list
  | Comments_of_post of Yojson.Safe.t list
  | Newest of
      { updated_at : float
      ; post_id : string option
      }
  | Readable
  | Not_read of board_read_error
  | Read_failed of string  (** The read raised. *)
[@@deriving yojson]

(** What this Keeper's Memory writer shows. *)
type memory_view =
  { turn_log : string
  ; turn_log_offset : int
  ; covers_through : Yojson.Safe.t
  ; covered : Yojson.Safe.t
  ; working_state : string option
  }
[@@deriving yojson]

type memory_stop =
  | Log_diverged of
      { expected : string
      ; observed : string
      }
  | Memory_unreadable
  | Log_unreadable
  | Store_unwritable
  | Raised of string
[@@deriving yojson]

type memory_answer =
  | Memory_view of memory_view
  | Memory_booting
  | Memory_stopped of memory_stop
  | No_memory_writer
[@@deriving yojson]

type server_read =
  | Board of board_read
  | Memory  (** How far this Keeper's turns are read, and what it was doing. *)
  | Approval of Yojson.Safe.t
      (** A question to the approval queue. One that writes finds what an earlier
          send of it wrote. *)
  | Question_timed_out of Yojson.Safe.t
      (** Nobody answered in time. An answer that still comes is kept for the
          same call made again. *)
[@@deriving yojson]

type read_answer =
  | Board_answer of board_answer
  | Memory_answer of memory_answer
  | Approval_answer of Yojson.Safe.t
  | Approval_refused of string
  | Question_kept
[@@deriving yojson]

type turn_lane =
  | Autonomous
  | Chat_operation
  | Maintenance
[@@deriving yojson]

type turn_in_flight =
  { lane : turn_lane
  ; started_at : float
  ; interrupt_token : string
  }
[@@deriving yojson]

type operations =
  { queued_count : int
  ; oldest_queued_created_at : float option
  ; has_claimable_queued : bool
  ; channel_observation_due : bool
  ; next_runtime_retry_wake : float option
  ; running_operation_id : string option
  ; terminal_count : int
  ; interrupted_count : int
  ; store_unavailable : bool
  }
[@@deriving yojson]

(** What the server shows of a Keeper it does not hold. *)
type projection =
  { phase : string
  ; conditions : conditions
  ; turn_in_flight : turn_in_flight option
  ; operations : operations
  ; chat_control_token : string
  ; meta_write_unsettled : bool
  ; pending_stimuli : int
  ; questions : Yojson.Safe.t list  (** What its Tool calls wait to be told. *)
  }

and conditions =
  { launch_pending : bool
  ; fiber_alive : bool
  ; operator_paused : bool
  ; stop_requested : bool
  ; restart_requested : bool
  ; drain_complete : bool
  }
[@@deriving yojson]

(** Whom an event for the server's own subscribers is about. *)
type about =
  | Workspace
  | Keeper of string
  | Operators
[@@deriving yojson]

type to_keeper =
  | Standing of
      { person_runtimes : string list
      ; tool_approval_mode : string
      }
      (** What the server holds that this process does not read for itself: the
          Runtimes made for a person, and whether a chat turn of the Keeper asks
          before its Tool calls. The first message of a connection, and sent
          again when either changes. The Keeper starts on the first one. *)
  | Deliver_stimulus of
      { request : request_id
      ; admission : stimulus_admission
      ; stimulus : Yojson.Safe.t
      }
  | Command_owner of
      { request : request_id
      ; command : owner_command
      }
  | Answer_question of
      { request : request_id
      ; answer : answer
      }
  | Wake  (** Look at the queue now. *)
  | Call_answer of
      { call_id : call_id
      ; answer : call_answer
      }
  | Read_answer of
      { read_id : read_id
      ; answer : read_answer
      }
  | Lending of Keeper_process_lending_wire.to_keeper
  | Stop
[@@deriving yojson]

type position =
  { seq : int
  ; index : int
  }
[@@deriving yojson]

type to_server =
  | Hello of
      { keeper_name : string
      ; pid : int
      ; projection : projection
      ; lending : Keeper_process_lending_wire.declaration
      }
  | Stimulus_answer of
      { request : request_id
      ; outcome : stimulus_outcome
      }
  | Owner_answer of
      { request : request_id
      ; outcome : owner_outcome
      }
  | Question_settled of
      { request : request_id
      ; settlement : question_settlement
      }
  | Projection of projection
  | Meta_committed  (** The Keeper's meta file changed. *)
  | Chat_frame of
      { operation_id : string
      ; position : position option
      ; frame : Yojson.Safe.t
      }
      (** One frame of an operation's stream, for the responses that watch it. *)
  | Broadcast of
      { about : about
      ; event : Yojson.Safe.t
      }
  | Call_server of
      { call_id : call_id
      ; call : server_call
      }
  | Lending of Keeper_process_lending_wire.to_server
  | Read of
      { read_id : read_id
      ; read : server_read
      }
  | Memory_asked_soon  (** Its writer may open its store. *)
  | Memory_turn_closed  (** A turn ended in the Keeper's turn log. *)
  | Call_settled of { call_id : call_id }
      (** The answer is where the process or the next one finds it, so nobody
          asks for this call again and the server drops its record. *)
[@@deriving yojson]
