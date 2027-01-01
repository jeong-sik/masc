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
    (** [None] for an account that is off, for one that cannot be called for
        this step, so that the server goes past it, and before the settings
        run. *)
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
        for a time its provider stated or for a person. *)
  ; resumes_at : float option
    (** When [answers_now] is [None], the first of the times the providers
        stated at which a turn is answered. [None] too when that takes a
        person. *)
  ; takes_spare : bool
    (** Whether the order lets a turn that nobody here answers go on in the
        spare one. *)
  ; goes_on_to_spare : bool
    (** Whether such a turn does go on there. [false] when the order does not
        let it, when there is no spare, for the spare order itself, when it has
        nobody for this one but those already called here, and while the server
        runs none of these settings ({!file}). *)
  ; spare_unreached : int list
    (** The steps of the spare order, from 0, that a turn of this one does not
        go on into: a model there has a narrower window than those here. *)
  }

(** What a job that is on goes without. No account coming back brings it. *)
type job_lack =
  | Output_limit
    (** It runs only with an output limit of its own. With one it calls the
        model it names, or the default order. *)
  | Model
    (** Nobody chose one, and the default is no order to follow. An output limit
        it goes without too is told once it has a model. *)
  | Able_account
    (** No account of its steps does this job: it is off, it does not say how
        many calls it takes at once or how long an answer may take, or its
        model cannot do the job. *)
  | Table
    (** An add-on asks for it and the file has no table for it. It does not
        follow the default order before a person has it do so. *)
[@@deriving enumerate]

type job =
  { name : string  (** As {!Runtime_schema.exact_lane_key}. *)
  ; description : string option
    (** What the add-on of the job says its model does. [None] for a job of
        MASC itself, which the screens have words for. *)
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

(** A patch that is on and calls the models of orders: its cables lead to panel
    seats or to judges. One that is off or refused calls none and is not told
    of. *)
type patch =
  { patch_id : string
  ; name : string
  ; orders : string list
    (** The orders those seats and judges name, each once. One of them may be
        gone: nobody answers there. *)
  ; follows_default : bool
    (** Whether one of them names no order, and so calls the default one. *)
  }

type answerer =
  { model : string
  ; effort : Llm_provider.Reasoning_effort.t option
  ; account : string
  }

type seat =
  { seat : Runtime_schema.media_seat
  ; step : step option  (** [None] when the file leaves the choice to MASC. *)
  ; answers_now : position option
    (** The one call of [step], when it is answered now. [None] too while there is no
        [step]. When nobody answers it, nobody reads images, but MASC goes on to
        [picked] to make them. *)
  ; picked : answerer option
    (** The model MASC finds by itself. To read images it is the first of
        {!Keeper_vision_tool.vision_runtime_ids}, while nobody chose one. To make
        them it is {!Runtime_agent.image_generator_at}, also while the chosen one is
        away. A Keeper whose own model makes images uses that one before any other.
        [None] when MASC finds none, and while it does not look for one. *)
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
  ; at : float
  ; by : answerer option
    (** [None] when the settings no longer have the runtime. *)
  }

type turn_start =
  { order : string
  ; next : place option
    (** Who answers a new turn: in the spare order when nobody of its own can be
        called. As {!order.answers_now}. [None] when nobody can be called. *)
  ; next_after : place list
    (** Whom the turn calls when [next] fails it, and then when each of these
        does, in turn and in the spare order too. An account that waits for a
        time its provider stated or for a person is not among them. A failure
        can say more than that it failed: when it is of an account that has used
        up what it may, the other steps on that account are not called before the
        time it states, or are called last when it states none. *)
  ; resumes_at : float option  (** As {!order.resumes_at}. *)
  ; skipped : skip list
    (** What it passes over to get to the one it calls first, and every account
        when it calls nobody. One it only calls last, for what this Keeper or MASC saw of it, is
        in [next_after] too. *)
  }

(** What a Keeper calls, by its own assignment or the default of these
    settings. *)
type given =
  | Order of turn_start
  | Nothing
    (** It is given no order, or in a text the server refuses a name that no order
        has. Nobody answers it. *)

type keeper =
  { name : string
  ; follows_default : bool
  ; given : given
  ; last_answered : answer option
  }

(** What the server does with the text on disk. *)
type file =
  | Runs  (** It runs it. So too when the disk does not answer. *)
  | Runs_another of Runtime_config_projection.config_source_revision
    (** This is the one it would run. A save with no change reads it in. *)
  | Would_run of Runtime_config_projection.config_source_revision
    (** It runs none, so no Keeper and no job runs. It would run this one, and a
        save with no change reads it in. *)
  | No_model_yet
    (** It runs none, for nobody has connected a model
        ({!Runtime_schema.has_no_model_yet}). The first order starts it. *)
  | Refused of string
    (** It runs none, and this is why not this one either: a save has to correct
        it. Of a text that does not parse there is nothing
        to show, and {!load} says why instead. *)

type t =
  { revision : Runtime_config_projection.config_source_revision
    (** The text these settings were read from. *)
  ; file : file
  ; context_cap : int option
  ; default_order : string option
  ; spare_order : string option
  ; orders : order list
  ; services : Models_account_view.t list
  ; keepers : keeper list
  ; jobs : job list
    (** Every job of MASC, every one the file has for an add-on, and those the
        add-ons ask for beside them. *)
  ; media : seat list  (** Every seat, filled or not. *)
  ; patches : patch list
  }

val job_lacks :
  Runtime_schema.config ->
  called:(string * string list) list ->
  (Runtime_schema.exact_output_lane_decl * job_lack option) list
(** Each of {!t.jobs} that the settings alone tell of, with what it goes without
    ({!job.lacks}) when it calls the runtimes [called] has by its
    {!Runtime_schema.exact_lane_key}. *)

val settings : unit -> (Runtime_schema.config, string) result
(** What {!load} shows: the settings the server runs, or before it runs any,
    the ones on disk. [Error] says why neither can be read. *)

val load :
  now:float ->
  config:Workspace.config ->
  described:(Runtime_schema.addon_lane * string) list ->
  asked:Runtime_schema.addon_lane list ->
  patches:Patchbay_toml.patch_doc list ->
  (t, string) result
(** {!settings}, with who answers now. [described] is what the add-ons say of
    their jobs, and [asked] the jobs that those that are on ask a model for.
    [patches] are the ones the server accepted, on or off. *)
