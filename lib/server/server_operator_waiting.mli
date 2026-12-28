(** Tells the desktop of the server's host what began to wait for its operator:
    a Keeper's or installation's question, a tool call or a Gate request held for approval, a Goal
    whose completion needs a confirmation.

    These are the Inbox lists of the dashboard that a person answers. The
    server compares them itself, so a notice is posted while no dashboard is
    open. Nothing is stored. *)

(** One wait. Only the operator's own Keepers count: a question or an approval
    of a person's Keeper is for that person. *)
type item =
  | Question of
      { ask_id : string
      ; keeper_name : string
      ; prompts : string list  (** every question of the ask, in order *)
      }
  | Installation_question of
      { declaration_id : string
      ; ask_id : string
      ; title : string
      ; count : int
      }
  | Held_tool_call of
      { approval_id : string
      ; keeper_name : string
      ; tool_name : string
            (** The tool alone: the question and the arguments can carry what
                the call would send. *)
      }
  | Gate_request of
      { approval_id : string
      ; keeper_name : string
      ; tool_name : string
      ; reason : Keeper_gate_person.reason
      }
      (** A Gate row that {!Keeper_gate_person.waits_for_person}. A row the Auto
          Judge takes is listed once the judge hands it over or stops on it, and
          while the judge has no call in flight. *)
  | Goal_confirmation of
      { goal_id : string
      ; title : string
      }

(** The lists, each read and compared by itself. *)
type source =
  | Questions
  | Installation_questions
  | Held_tool_calls
  | Gate_requests
  | Goal_confirmations

val current : config:Workspace.config -> source -> (item list, string) result
(** What waits now in one list. [Error] when the list, or whose Keeper an entry
    belongs to, cannot be read. *)

type change =
  | Began of item
      (** A wait began, or the same Gate request needs attention for a
          different reason. A new notice replaces the same Inbox slot. *)
  | Ended of item  (** the read before held a wait this read does not *)

val source_of_item : item -> source

val dashboard_source : source -> string
(** The dashboard's name for the list: [asks], [addon_asks], [approvals], [gate] or
    [planning]. *)

(** What a notice of one wait says, wherever it is shown. *)
type notice =
  { path : string  (** the item's address in the dashboard, after [#] *)
  ; title : string
  ; body : string
  ; topic : string
        (** The MD5 of [path], 32 lowercase hex characters: one notice slot per
            wait, so a later notice of it replaces an earlier one. *)
  }

val notice : item -> notice

val tell_operator : change -> unit
(** [Began] posts a notice through {!Notify.notify_operator} whose click opens
    the item in the dashboard's Inbox. [Ended] takes that notice off the
    desktop: it was answered, decided, withdrawn or timed out. *)

val install :
  sw:Eio.Switch.t -> config:Workspace.config -> tellers:(change -> unit) list -> unit
(** Reads every list once, then reads a list again each time the server
    announces a change to it, and passes each {!change} to every teller in
    order. Each teller takes its changes from a queue and a fiber of its own
    on [sw]: a teller that is slow or raises holds back neither the reads nor
    another teller.

    The first read tells nothing: what waits when a server starts was told when
    it began to wait. A held tool call does not outlive its server, so the notice
    of one that a stopped server held stays until it is dismissed. A list whose first
    read fails counts as empty, so the next read tells all it holds. After that
    a list that cannot be read is logged and keeps what it last held.

    Install after the durable Gate queue is loaded and before a Keeper starts:
    an earlier first read would take the loaded rows for new ones. *)
