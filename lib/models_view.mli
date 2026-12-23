(** What the models screens of the dashboard and the TUI show (RFC
    models-are-accounts-and-orders): the orders, who answers each of them now,
    the accounts, what every Keeper calls next, and what MASC itself calls. A
    screen shows these answers and works none of them out again. *)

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
    (** What is wrong with the step it loaded, so that the server goes past it.
        One of a job that is off has it too: a job that no step of its own can
        answer is not turned on. *)
  }

type order =
  { name : string
  ; context_limit : int option
  ; window : int option
    (** The narrowest step: a turn goes on into any of them. *)
  ; steps : step list
  ; answers_now : position option
    (** Where a turn that starts now is answered, for a Keeper that starts at
        the first account. An account on a rest that no provider dated is
        called, last, so it can be this one. [None] when every account waits
        for a time its provider stated or for a person, and when the turn ends
        at an account that needs a key and names none. *)
  ; resumes_at : float option
    (** When [answers_now] is [None], the first of the times the providers
        stated at which a turn is answered. [None] too when that takes a
        person. *)
  ; fusion_seats : string list
  ; spare_unreached : int list
    (** The steps of the spare order, from 0, that a turn of this one does not
        go on into: a model there has a narrower window than those here. *)
  }

(** What a job that is on goes without. No account coming back brings it. *)
type job_lack =
  | Output_limit  (** It runs only with an output limit of its own. *)
  | Model  (** Nobody chose one, and the default is no order to follow. *)
  | Able_account
    (** No account of its steps does this job: it is off, it does not say how
        many calls it takes at once or how long an answer may take, or its
        model cannot do the job. *)
[@@deriving enumerate]

type job =
  { name : string  (** As {!Runtime_schema.exact_lane_key}. *)
  ; required : bool  (** MASC does not run without it. *)
  ; enabled : bool
  ; max_output_tokens : int option
  ; follows_default : bool
    (** The file names no model for it, and [steps] are those of the default
        order. *)
  ; steps : step list  (** Empty when nobody chose a model: the job does not run. *)
  ; lacks : job_lack option
    (** [None] for a job that is off, and while MASC cannot say who does it. *)
  ; answers_now : position option
    (** Where the job is answered when it runs now. It passes over the accounts
        that cannot do the job. A failure does not put one last, unlike in an
        {!order}. [None] for a job that is off. *)
  ; resumes_at : float option  (** As {!order.resumes_at}. *)
  }

type seat =
  { seat : Runtime_schema.media_seat
  ; step : step option  (** [None] when the file leaves the choice to MASC. *)
  }

type place =
  { order : string
  ; position : position
  }

type skip =
  { place : place
  ; standing : Runtime_standing.standing
  }

type answerer =
  { service : Runtime_service.t
  ; model : string
  ; effort : Llm_provider.Reasoning_effort.t option
  ; account : string
  }

type answer =
  { runtime_id : string
  ; at : float
  ; by : answerer option
    (** [None] when the settings no longer have the runtime. *)
  }

type turn_start =
  { order : string
  ; next : place option
    (** Where a new turn is answered, in the spare order when nobody of its own
        can be called. As {!order.answers_now}. *)
  ; resumes_at : float option  (** As {!order.resumes_at}. *)
  ; skipped : skip list
    (** What it passes over to get to [next]. An account that names no key and
        ends the turn is the last of them. *)
  }

type keeper =
  { name : string
  ; follows_default : bool
  ; start : turn_start option
    (** [None] when it is given something that is not an order: a lane or one
        runtime. It may well be answered; nothing is said of who does. *)
  ; last_answered : answer option
  }

type t =
  { revision : Runtime.config_source_revision
    (** The text these settings were read from. *)
  ; changed_revision : Runtime.config_source_revision option
    (** The text on disk, when the server runs another one or, before it runs any,
        when it would load this one. A save with no change reads it in. *)
  ; context_cap : int option
  ; default_order : string option
  ; spare_order : string option
  ; orders : order list
  ; services : Models_account_view.t list
  ; keepers : keeper list
  ; jobs : job list
    (** Every job of MASC and of its add-ons, but one that lists runtime ids. A
        change writes steps alone, so it could not put the ids back. *)
  ; media : seat list  (** Every seat, but one that names a runtime id. *)
  }

val job_lacks :
  Runtime_schema.config ->
  called:(string * string list) list ->
  (Runtime_schema.exact_output_lane_decl * job_lack option) list
(** Each of {!t.jobs} for the settings, with what it goes without
    ({!job.lacks}) when it calls the runtimes [called] has by its
    {!Runtime_schema.exact_lane_key}. *)

val settings : unit -> (Runtime_schema.config, string) result
(** What {!load} shows: the settings the server runs, or before it runs any,
    the ones on disk. [Error] says why neither can be read. *)

val load : now:float -> config:Workspace.config -> (t, string) result
(** {!settings}, with who answers now. *)
