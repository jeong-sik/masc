(* The messages between the masc server and one Keeper process.

   Both ends compare a digest ({!Keeper_process_wire_digest}) before the first
   message, so two builds that disagree never decode each other's frames. Every
   value whose type is declared elsewhere crosses in the JSON its own durable
   store writes, and the receiver parses it with that store's decoder. The digest
   covers this file and the files of those decoders, which the dune rule beside
   it lists: a new nested value adds its file there. *)

(** A request the server sent; the answer names it. *)
type request_id = int [@@deriving yojson]

(** Counted by one Keeper process from 0 on, and the same on every send of that
    call. The next process counts from 0 again. *)
type call_id = int [@@deriving yojson]

type stimulus_outcome =
  | Stimulus_queued
  | Stimulus_already_present
  | Stimulus_shutdown_reserved of string
  | Stimulus_storage_error of string
[@@deriving yojson]

type operation_outcome =
  | Operation_accepted of
      { existing : bool
      ; queued_count : int
      }
  | Operation_refused of string
[@@deriving yojson]

type tool_output =
  { data : Yojson.Safe.t
  ; retained_artifacts : Yojson.Safe.t list
  ; content_blocks : Yojson.Safe.t list option
  ; metadata : Yojson.Safe.t option
  ; tool_name : string
  ; duration_ms : float
  }
[@@deriving yojson]

type tool_failure =
  { effect_disposition : string
  ; class_ : string
  ; message : string
  ; explicit_data : Yojson.Safe.t option
  ; metadata : Yojson.Safe.t option
  ; tool_name : string
  ; duration_ms : float
  }
[@@deriving yojson]

type tool_result =
  | Tool_completed of tool_output
  | Tool_deferred of tool_output
  | Tool_failed of tool_failure
[@@deriving yojson]

(** What the server does for a Keeper process. The Keeper is the one the
    connection belongs to, so a call never names it. *)
type server_call =
  | Board_tool of
      { board_name : string
      ; turn_ref : string option
      ; result_projection : result_projection
      ; args : Yojson.Safe.t
      }
  | Registered_tool of
      { name : string
      ; args : Yojson.Safe.t
      }
      (** A tool the server's tool registry dispatches by its name. *)

and result_projection =
  | Store_above of int
  | Inline_up_to of int
[@@deriving yojson]

type call_answer =
  | Answered of tool_result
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

type operation_state =
  | Queued
  | Running of { started_at : float }
  | Succeeded of { completed_at : float }
  | Failed of
      { completed_at : float
      ; detail : string
      }
  | Cancelled of { completed_at : float }
[@@deriving yojson]

type projection =
  { phase : string
  ; turn_in_flight : bool
  ; queued_operations : int
  ; running_operation : string option
  ; pending_stimuli : int
  }
[@@deriving yojson]

type to_keeper =
  | Standing of { person_runtimes : string list }
      (** What the server's authorization log says that this process does not
          read for itself: the Runtimes made for a person. The first message of
          a connection, and sent again when the list changes. The Keeper starts
          on the first one. *)
  | Deliver_stimulus of
      { request : request_id
      ; stimulus : Yojson.Safe.t
      }
  | Submit_operation of
      { request : request_id
      ; operation_id : string
      ; source : Yojson.Safe.t
      ; input : Yojson.Safe.t
      }
  | Call_answer of
      { call_id : call_id
      ; answer : call_answer
      }
  | Board_answer of
      { read_id : call_id
      ; answer : board_answer
      }
  | Lending of Keeper_process_lending_wire.to_keeper
  | Stop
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
  | Operation_answer of
      { request : request_id
      ; outcome : operation_outcome
      }
  | Projection of projection
  | Operation_state of
      { operation_id : string
      ; state : operation_state
      }
  | Call_server of
      { call_id : call_id
      ; call : server_call
      }
  | Lending of Keeper_process_lending_wire.to_server
  | Read_board of
      { read_id : call_id
      ; read : board_read
      }
  | Calls_settled of { below : call_id }
      (** No call with a lower number waits for an answer or is sent again, so
          the server drops what it recorded of them and never runs one. *)
[@@deriving yojson]
