(** See [request_wire_observer.mli]. *)

type phase = Pre_dispatch_serialization [@@deriving yojson, show]

type message_rows =
  { input_message_count : int
  ; source_indices_by_wire_row : int list list
  }
[@@deriving yojson, show]

type chat_rows =
  { history_length : int
  ; system_prefix : bool
  ; source_by_row : int list
  }
[@@deriving yojson, show]

type message_layout =
  | Grouped of message_rows
  | Chat of chat_rows
[@@deriving show]

(* Grouped rows predate the variant. Preserve their encoding in archived
   observations and in Keeper's separate reply-position records. *)
let message_layout_to_yojson = function
  | Grouped rows -> message_rows_to_yojson rows
  | Chat rows -> `Assoc [ "chat", chat_rows_to_yojson rows ]
;;

let message_layout_of_yojson = function
  | `Assoc [ ("chat", json) ] ->
    Result.map (fun rows -> Chat rows) (chat_rows_of_yojson json)
  | json -> Result.map (fun rows -> Grouped rows) (message_rows_of_yojson json)
;;

type observation =
  { phase : phase
  ; capture_id : string option
  ; provider : string
  ; model : string
  ; http_codec : string
  ; stream : bool
  ; body_bytes : int
  ; body_sha256 : string
  ; message_rows : message_layout option [@default None] [@opaque]
  }
[@@deriving yojson, show]

type rejection = { reason : string } [@@deriving yojson, show]
type try_observe = observation -> (unit, rejection) result

type failure_cause =
  | Observer_rejected of rejection
  | Observer_raised of
      { message : string
      ; backtrace : string
      }
[@@deriving yojson, show]

type failure =
  { observation : observation
  ; cause : failure_cause
  }
[@@deriving yojson, show]

let observation ~capture_id ~provider ~model ~http_codec ~stream ~body =
  { phase = Pre_dispatch_serialization
  ; capture_id
  ; provider
  ; model
  ; http_codec
  ; stream
  ; body_bytes = String.length body
  ; body_sha256 = Agent_core_sha256.hex body
  ; message_rows = None
  }
;;

let observe try_observe observation =
  match try_observe observation with
  | Ok () -> Ok ()
  | Error rejection -> Error { observation; cause = Observer_rejected rejection }
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Reserved_exn.reraise_if_reserved exn;
    Error
      { observation
      ; cause =
          Observer_raised
            { message = Printexc.to_string exn
            ; backtrace = Printexc.raw_backtrace_to_string backtrace
            }
      }
;;

let observed_input : (observation * Types.message list) option Atomic.t Eio.Fiber.key =
  Eio.Fiber.create_key ()
;;

let observe_input ~messages try_observe observation =
  let live = Atomic.make (Some (observation, messages)) in
  Eio.Fiber.with_binding observed_input live (fun () ->
    Fun.protect
      ~finally:(fun () -> Atomic.set live None)
      (fun () -> observe try_observe observation))
;;

let matches_input observation messages =
  match Option.bind (Eio.Fiber.get observed_input) Atomic.get with
  | Some (offered, input) -> observation == offered && messages == input
  | None -> false
;;

let matches_history layout ~http_codec ~(roles : Types.role list) =
  let length = List.length roles in
  let rec grouped previous = function
    | [] -> true
    | [] :: _ -> false
    | (source :: group) :: rest -> check_group previous source group rest
  and check_group previous source group rest =
    previous < source && source < length
    && match group with
       | [] -> grouped source rest
       | next :: tail -> check_group source next tail rest
  in
  match layout with
  | Grouped { input_message_count; source_indices_by_wire_row } ->
    String.equal http_codec (Provider_http_codec.fingerprint_tag Provider_http_codec.anthropic_messages)
    && input_message_count = length && grouped (-1) source_indices_by_wire_row
  | Chat { history_length; system_prefix = _; source_by_row } ->
    let roles = Array.of_list roles in
    let rec check previous = function
      | [] -> true
      | source :: rest ->
        source >= 0 && source < length
        && (previous < source || (previous = source && roles.(source) = Types.Tool))
        && check source rest
    in
    Provider_http_codec.is_chat_completions_tag http_codec
    && history_length = length && check (-1) source_by_row
;;

let references layout index =
  match layout with
  | Grouped rows -> List.exists (List.mem index) rows.source_indices_by_wire_row
  | Chat rows -> List.mem index rows.source_by_row
;;
