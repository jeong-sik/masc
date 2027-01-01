(** What the Models screen shows: the orders, the accounts, the jobs MASC runs
    itself and where each Keeper is answered (RFC
    models-are-accounts-and-orders D9, D10). {!Wire_models_read} reads it.

    The server decides who answers now and who was passed over. Nothing here
    works that out again. *)

(** How hard a model reasons, weakest first. *)
type effort =
  | Effort_none
  | Effort_minimal
  | Effort_low
  | Effort_medium
  | Effort_high
  | Effort_xhigh
  | Effort_max
  | Effort_ultra

val all_efforts : effort list
val effort_token : effort -> string
val effort_of_token : string -> effort option

type spec = {
  service : string;
  model : string;
  effort : effort option;  (** [None] sends nothing: the service decides. *)
  thinking : bool option;  (** The switch of a model that only has one. *)
  accounts : string list option;
      (** The accounts this step alone calls, in order. [None] follows the
          service's own order. *)
  request : (string * Yojson.Safe.t) list;
      (** Values such as a temperature. The screen does not edit them, and
          every write sends them back. *)
}
(** What a step says in the file, and all a write needs to say it again. *)

val equal_spec : spec -> spec -> bool

(** A model MASC chose, and the account it calls it on. *)
type pick = {
  model : string;
  effort : effort option;
  account : string;
}

type call = {
  account : string;
  runtime_id : string;
  enabled : bool;
  standing : Wire_runtime_standing.t option;
      (** [None] for an account that is switched off. *)
}

type step = {
  spec : spec;
  window : int option;  (** [None] when no account can take the step. *)
  calls : call list;  (** In the order they are called. *)
  refusal : string option;
      (** Why the server goes past the step, in its own words: its catalog says
          the step cannot be called as it is written. *)
}

type position = {
  step : int;  (** Counted from 0. *)
  account : string;
  runtime_id : string;
}

type order = {
  name : string;
  context_limit : int option;  (** Stands in for the common limit. *)
  window : int option;
      (** What a turn on this order fits in: its narrowest step. [None] when no
          account of the order can run it. *)
  steps : step list;
  answers_now : position option;
  resumes_at : float option;
  takes_spare : bool;
      (** Whether the order lets a turn that nobody in it answers go on to the
          spare one. *)
  goes_on_to_spare : bool;  (** Whether such a turn does go on there. *)
  spare_unreached : int list;
      (** The steps of the spare order, counted from 0, that a turn of this order
          does not go on to: it may be longer than they read at once. *)
}

type service_kind =
  | Client  (** An official command-line client. *)
  | Api

type service_start =
  | First
  | By_keeper

type billing =
  | Subscription
  | Api_key
  | Local

type usage_window =
  | Five_hour
  | Seven_day
  | Minutes of int
  | Five_hour_extra
  | Seven_day_extra
  | Month
  | Whole_plan
  | Current
  | Key_credit
  | Key_spend
  | Session
  | Included_credit
  | Purchased_credit
  | Balance
  | Extra_credit
  | Free_requests
  | Tool_calls
  | Other_window  (** Only the label says what it is. *)

type usage = {
  window : usage_window;
  label : string option;  (** The provider's own name for the window. *)
  used_fraction : float option;  (** Can pass 1. [None] for a balance. *)
  remaining : float option;
  currency : string option;
  resets_at : float option;
  observed_at : float;  (** When the provider last said so. *)
}

type account = {
  name : string;
  label : string;
  place : int option;
      (** The account's place in its service's order. [None] is kept aside:
          only a step that names it calls it. While the service is
          [undecided] every account's place is [None]. *)
  enabled : bool;
  billing : billing;
  login : string option;
  login_command : string option;
      (** What a person types at a terminal of the server's computer to sign in
          again. [None] when the server opens the login itself, and when the
          account has none: it spends a key, or is a server at an address. *)
  same_login_as : string list;
  scope_id : string option;
      (** Which login of a client it is, as an id. A login is sent with it, which the
          server refuses when the account has another one by then. *)
  standing : Wire_runtime_standing.t option;
  refused_at : float option;
      (** When it last refused, while it refuses every call. [None] when only its
          key is missing. *)
  usage : usage list;
  max_concurrent : int option;
  lists_models : bool;
      (** Its server can be asked which models it has. *)
}

type offer = {
  model : string;
  window : int option;  (** [None] when a person has to say how large. *)
  efforts : effort list option;
      (** [Some []] has none to choose. [None] is a service that does not
          say. *)
  unverified_efforts : effort list option;
      (** A local allowance that may be extended on explicit selection. *)
  thinking_switch : bool;
  takes_tools : bool;
  takes_images : bool option;
  makes_images : bool option;
  described : bool;  (** Written in the file, not known to the catalog. *)
}

type service = {
  name : string;
  label : string;
  kind : service_kind;
  start : service_start;
  accounts : account list;
  undecided : bool;
      (** Two or more accounts are on and nobody said which goes first. *)
  offers : offer list;
  unknown_model_efforts : effort list option;
      (** What the [efforts] of an offer say, of a model that neither the offers
          nor the server of an account name. *)
}

type keeper_position = {
  order : string;
  step : int;
  account : string;
  runtime_id : string;
}

type skip = {
  order : string;
  step : int;
  account : string;
  standing : Wire_runtime_standing.t;
}

type last_answer = {
  runtime_id : string;
  model : string option;
      (** [None] when the settings no longer have what answered then. Only its
          id is left. *)
  effort : string option;
  at : float;
}

(** A patch that is on and whose seats or judges call orders. *)
type patch = {
  name : string;
  orders : string list;  (** The orders it names. One of them may be gone. *)
  follows_default : bool;  (** Whether it calls the default order as well. *)
}

type keeper = {
  name : string;
  order : string option;
      (** [None] when it is on none, and nobody answers it. *)
  follows_default : bool;
  next : keeper_position option;
  next_after : keeper_position list;
      (** Who is called when [next] does not answer, then when that one does not,
          and so on, on the spare order too. One that waits for a time its provider
          said or for a person is not among them. *)
  resumes_at : float option;
  skipped : skip list;
  last_answered : last_answer option;
}

(** What the server does with the settings file. *)
type file =
  | Running  (** It runs what the file says. *)
  | Unread of { revision : string; is_running : bool }
      (** It would run the file and has not read it. Meanwhile it goes on with the
          settings it had, or runs none at all. Every write is refused until it reads
          the file. *)
  | Rejected of string
      (** Why it does not run the file, in its own words. It runs nothing until a save
          corrects that. *)
  | No_model_yet
      (** No order is in the file so far, as in a new workspace. There is nothing to run
          and nothing wrong. *)

type job_steps =
  | Own of step list  (** What the settings say for the job. *)
  | Followed of step list
      (** The settings say nothing for it, so it follows the default order. These
          are the steps of that order. An account among their calls that cannot do
          the job is not called for it. *)
  | No_steps

type job_lack =
  | Output_limit
      (** The length of its answers. Once that is set it follows the default
          order. *)
  | Model  (** It has none, and there is no default order to follow. *)
  | Able_account  (** Nobody its steps call can do the job. *)
  | Table
      (** The settings say nothing of this job of an Add-on. It follows the default
          order only after a person has it do so. *)

type job = {
  name : string;
  description : string option;
      (** What an Add-on says of its own job. *)
  required : bool;
  enabled : bool;
  max_output_tokens : int option;
  steps : job_steps;
  lacks : job_lack option;
      (** Why it does not run although it is on. A person has to change
          something: waiting does not help. *)
  answers_now : position option;
  resumes_at : float option;
}

type media_seat =
  | Reads_images
  | Makes_images

type media = {
  seat : media_seat;
  step : step option;  (** [None] leaves the choice to MASC. *)
  answers_now : position option;
      (** The one call of [step], when it is answered now. *)
  picked : pick option;
      (** The model MASC finds by itself: while nobody chose one, and to make images
          also while the chosen one is away. [None] when it finds none, and while it
          does not look for one. *)
}

type t = {
  revision : string;  (** Sent back with every write. *)
  file : file;
  context_cap : int option;
  default_order : string option;
  spare_order : string option;
  orders : order list;
  services : service list;
  keepers : keeper list;
  jobs : job list;
  media : media list;
  patches : patch list;
}

val unread : t -> string option
(** The revision of the file the server has yet to read. *)
