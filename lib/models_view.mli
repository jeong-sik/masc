(** What the models screens of the dashboard and the TUI show (RFC
    models-are-accounts-and-orders): the orders, who answers each of them now,
    the accounts, and what every Keeper calls next. A screen shows these
    answers and works none of them out again. *)

type position =
  { step : int  (** From 0. *)
  ; account : string
  ; runtime_id : string
  }

type call =
  { account : string
  ; runtime_id : string
  ; enabled : bool
  ; standing : Runtime_standing.standing option
    (** [None] for an account that is off, and before the settings run. *)
  ; last_answered_at : float option
  ; failed_attempt : Runtime_candidate_backpressure.failed_attempt option
  }

type step =
  { asks : Runtime_schema.order_step
  ; window : int option  (** [None] when no account that is on runs it. *)
  ; calls : call list  (** In the order they are called. *)
  ; refusal : string option
    (** Why the server goes past the step it loaded: its catalog says the step
        cannot run. *)
  }

type order =
  { name : string
  ; context_limit : int option
  ; window : int option
    (** The narrowest step: a turn goes on into any of them. *)
  ; steps : step list
  ; answers_now : position option
    (** For a Keeper that starts at the first account. [None] when nobody can
        be called. *)
  ; resumes_at : float option
    (** When [answers_now] is [None], the first time a call may go out
        again. *)
  ; fusion_seats : string list
  ; spare_unreached : int list
    (** The steps of the spare order, from 0, that a turn of this one does not
        go on into: a model there has a narrower window than those here. *)
  }

type place =
  { order : string
  ; position : position
  }

type skip =
  { place : place
  ; standing : Runtime_standing.standing
  }

type answer =
  { runtime_id : string
  ; service : Runtime_service.t option
    (** [None] when the file no longer has the runtime. *)
  ; model : string
  ; effort : Llm_provider.Reasoning_effort.t option
  ; account : string
  ; at : float
  }

type keeper =
  { name : string
  ; order : string option
    (** [None] when it is given something that is not an order. *)
  ; follows_default : bool
  ; next : place option
    (** Where its next turn starts, in the spare order when its own cannot
        be called. *)
  ; resumes_at : float option
  ; skipped : skip list  (** What it passes over to get to [next]. *)
  ; last_answered : answer option
  }

type t =
  { revision : Runtime.config_source_revision
    (** The text these settings were read from. *)
  ; changed_revision : Runtime.config_source_revision option
    (** The text on disk, when it is another one. *)
  ; context_cap : int option
  ; default_order : string option
  ; spare_order : string option
  ; orders : order list
  ; services : Models_account_view.t list
  ; keepers : keeper list
  }

val load : now:float -> config:Workspace.config -> (t, string) result
(** The settings the server runs, or before it runs any, the ones on disk.
    [Error] says why neither can be read. *)
