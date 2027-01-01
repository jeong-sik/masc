module Standing = Wire_runtime_standing

type effort =
  | Effort_none
  | Effort_minimal
  | Effort_low
  | Effort_medium
  | Effort_high
  | Effort_xhigh
  | Effort_max
  | Effort_ultra

type spec = {
  service : string;
  model : string;
  effort : effort option;
  thinking : bool option;
  accounts : string list option;
  request : (string * Yojson.Safe.t) list;
}

type pick = {
  model : string;
  effort : effort option;
  account : string;
}

type call = {
  account : string;
  runtime_id : string;
  enabled : bool;
  standing : Standing.t option;
}

type step = {
  spec : spec;
  window : int option;
  calls : call list;
  refusal : string option;
}

type position = { step : int; account : string; runtime_id : string }

type order = {
  name : string;
  context_limit : int option;
  window : int option;
  steps : step list;
  answers_now : position option;
  resumes_at : float option;
  takes_spare : bool;
  goes_on_to_spare : bool;
  spare_unreached : int list;
}

type service_kind = Client | Api
type service_start = First | By_keeper
type billing = Subscription | Api_key | Local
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
  | Other_window

type usage = {
  window : usage_window;
  label : string option;
  used_fraction : float option;
  remaining : float option;
  currency : string option;
  resets_at : float option;
  observed_at : float;
}

type account = {
  name : string;
  label : string;
  place : int option;
  enabled : bool;
  billing : billing;
  login : string option;
  login_command : string option;
  same_login_as : string list;
  scope_id : string option;
  standing : Standing.t option;
  refused_at : float option;
  usage : usage list;
  max_concurrent : int option;
  lists_models : bool;
}

type offer = {
  model : string;
  window : int option;
  efforts : effort list option;
  unverified_efforts : effort list option;
  thinking_switch : bool;
  takes_tools : bool;
  takes_images : bool option;
  makes_images : bool option;
  described : bool;
}

type service = {
  name : string;
  label : string;
  kind : service_kind;
  start : service_start;
  accounts : account list;
  undecided : bool;
  offers : offer list;
  unknown_model_efforts : effort list option;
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
  standing : Standing.t;
}

type last_answer = {
  runtime_id : string;
  model : string option;
  effort : string option;
  at : float;
}

type patch = { name : string; orders : string list; follows_default : bool }

type keeper = {
  name : string;
  order : string option;
  follows_default : bool;
  next : keeper_position option;
  next_after : keeper_position list;
  resumes_at : float option;
  skipped : skip list;
  last_answered : last_answer option;
}

type file =
  | Running
  | Unread of { revision : string; is_running : bool }
  | Rejected of string
  | No_model_yet

type job_steps = Own of step list | Followed of step list | No_steps
type job_lack = Output_limit | Model | Able_account | Table

type job = {
  name : string;
  description : string option;
  required : bool;
  enabled : bool;
  max_output_tokens : int option;
  steps : job_steps;
  lacks : job_lack option;
  answers_now : position option;
  resumes_at : float option;
}

type media_seat = Reads_images | Makes_images
type media = {
  seat : media_seat;
  step : step option;
  answers_now : position option;
  picked : pick option;
}

type t = {
  revision : string;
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

let all_efforts =
  [
    Effort_none;
    Effort_minimal;
    Effort_low;
    Effort_medium;
    Effort_high;
    Effort_xhigh;
    Effort_max;
    Effort_ultra;
  ]

let effort_token = function
  | Effort_none -> "none"
  | Effort_minimal -> "minimal"
  | Effort_low -> "low"
  | Effort_medium -> "medium"
  | Effort_high -> "high"
  | Effort_xhigh -> "xhigh"
  | Effort_max -> "max"
  | Effort_ultra -> "ultra"

let effort_of_token token =
  List.find_opt (fun effort -> String.equal (effort_token effort) token) all_efforts

let equal_spec (a : spec) (b : spec) =
  String.equal a.service b.service
  && String.equal a.model b.model
  && Option.equal ( = ) a.effort b.effort
  && Option.equal Bool.equal a.thinking b.thinking
  && Option.equal (List.equal String.equal) a.accounts b.accounts
  && List.equal
       (fun (ka, va) (kb, vb) -> String.equal ka kb && Yojson.Safe.equal va vb)
       a.request b.request

let unread settings =
  match settings.file with
  | Unread { revision; _ } -> Some revision
  | Running | Rejected _ | No_model_yet -> None
