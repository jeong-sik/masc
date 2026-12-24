(** Canonical connector trigger-policy parameters.

    Gateway admission and connector observations use these same typed handles.
    The runtime override registry lives below the root masc library, so a
    disconnected connector does not need an upward dependency or a mirrored
    last-known policy. Configured defaults are installed by gateway bootstrap
    before transport credential checks; overrides keep their persisted keys. *)

(** Register a parameter whose values carry names.  [to_string] / [of_string]
    are the owning module's own spelling, so the wire form, the runtime.toml
    form and the picker label are one vocabulary rather than three.

    [choices] is what a picker may offer.  A domain that is only partly closed
    lists its closed names there and still accepts the rest through
    [of_string]: the picker walks the common values and the parameterized form
    is typed. *)
let register_enum ~key ~default ~to_string ~of_string ~choices ~description
    ?restore_rejected () =
  Runtime_params.register
    ~key
    ~default
    (* [of_string] is the judge.  A value that does not survive the round trip
       is not one this param holds, whatever handed it over. *)
    ~validate:(fun v ->
      match of_string (to_string v) with
      | Ok (_ : 'a) -> Ok ()
      | Error detail -> Error (Printf.sprintf "%s: %s" key detail))
    ~serialize:(fun v -> `String (to_string v))
    ~deserialize:(fun json ->
      match json with
      | `String raw -> of_string raw
      | other ->
          Error
            (Printf.sprintf
               "deserialize_enum: expected JSON string, got %s"
               (Json_util.kind_name other)))
    ?restore_rejected
    ~meta:{ description; value_type = "enum";
            min_value = None; max_value = None; choices }
    ()

(* ── connector trigger surface ───────────────────────────────── *)

(* What a connector's gateway resolved from runtime.toml at startup. The
   param default reads this rather than walking the config file itself,
   because [Runtime_params.get] calls the default thunk on
   every read and a policy check happens per inbound message: resolution is a
   file read, and it belongs to boot.

   A gateway that never starts (no bot token) leaves the hardcoded baseline
   here.  The gateways therefore install this before checking their token, so
   the params surface reports the configured policy even for a connector that
   is switched off — otherwise the screen would say [mention_or_thread] while
   runtime.toml said something else. *)
let discord_configured =
  ref (Discord_gateway_state.Mention_or_thread : Discord_gateway_state.trigger_policy)

let slack_configured =
  ref (Slack_gateway_state.Mention_or_thread : Slack_gateway_state.trigger_policy)

(* The connectors status shows the effective policy, which falls back to
   this value. A gateway sets it once as it starts. *)
let set_discord_configured policy =
  discord_configured := policy;
  Gate_connector_announce.changed ~connector_id:Gate_connector_announce.discord

let set_slack_configured policy =
  slack_configured := policy;
  Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack

(* Discord also takes [user_only:<id>], which is left out of [choices] on
   purpose: it carries an id, so it is not a value a picker can offer. The
   parser still accepts it, and the operator types that form. Slack names no
   person here: each Keeper's app has its own owner and invited guests. *)
let trigger_policy_choices = [ "mention_only"; "mention_or_thread"; "all" ]

(* The two connectors share the values but not what [mention_or_thread]
   admits: a Slack thread reply needs a thread the Keeper joined (RFC
   a-keeper-has-its-own-slack-app §3.5). *)
let trigger_policy_description ~mention_or_thread =
  "봇이 언제 응답하는가 — mention_only: 멘션된 글만. mention_or_thread: "
  ^ mention_or_thread
  ^ ". all: 사람이 쓴 모든 글"

(* Dropping an existing user restriction at restart would expose the configured
   default, possibly [All]. A malformed stored ID cannot match any author. *)
let restore_discord_restriction = function
  | `String raw ->
    (match Discord_gateway_state.parse_stored_trigger_policy raw with
     | Ok (User_only _ as policy) -> Some policy
     | Ok (Mention_only | Mention_or_thread | All) | Error _ -> None)
  | _ -> None

(** Which Discord messages start a turn. *)
let discord =
  register_enum
    ~key:"discord.trigger_policy"
    ~default:(fun () -> !discord_configured)
    ~to_string:Discord_gateway_state.trigger_policy_to_string
    ~of_string:Discord_gateway_state.parse_trigger_policy
    ~restore_rejected:restore_discord_restriction
    ~choices:trigger_policy_choices
    ~description:
      (trigger_policy_description ~mention_or_thread:"멘션 또는 스레드 안의 모든 글"
       ^ ". user_only:<id> 로 한 사람만 받을 수도 있다")
    ()

(** Which Slack messages start a turn. *)
let slack =
  register_enum
    ~key:"slack.trigger_policy"
    ~default:(fun () -> !slack_configured)
    ~to_string:Slack_gateway_state.trigger_policy_to_string
    ~of_string:Slack_gateway_state.parse_trigger_policy
    ~choices:trigger_policy_choices
    ~description:
      (trigger_policy_description
         ~mention_or_thread:"멘션, 또는 Keeper 가 들어간 스레드의 글. 나머지 스레드 글은 주변 메시지로 받는다")
    ()

let announce_param_change ~key =
  if String.equal key (Runtime_params.key slack)
  then Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack
  else if String.equal key (Runtime_params.key discord)
  then Gate_connector_announce.changed ~connector_id:Gate_connector_announce.discord

