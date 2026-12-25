(** See [wire_observer.mli]. *)

type observation =
  { capture_id : string option
  ; provider : string
  ; model : string
  ; redacted_chunk : string
  }
[@@deriving yojson, show]

type rejection = { reason : string } [@@deriving yojson, show]
type try_observe = observation -> (unit, rejection) result
type observe_chunk = provider:string -> model:string -> chunk:string -> unit

type failure_cause =
  | Observer_rejected of rejection
  | Observer_raised of
      { message : string
      ; backtrace : string
      }
[@@deriving yojson, show]

type failure =
  { capture_id : string option
  ; provider : string
  ; model : string
  ; cause : failure_cause
  }
[@@deriving yojson, show]

let observe try_observe ~capture_id ~provider ~model ~chunk =
  let observation =
    { capture_id; provider; model; redacted_chunk = Secret_redactor.redact_string chunk }
  in
  match try_observe observation with
  | Ok () -> Ok ()
  | Error rejection ->
    Error { capture_id; provider; model; cause = Observer_rejected rejection }
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Reserved_exn.reraise_if_reserved exn;
    Error
      { capture_id
      ; provider
      ; model
      ; cause =
          Observer_raised
            { message = Printexc.to_string exn
            ; backtrace = Printexc.raw_backtrace_to_string backtrace
            }
      }
;;
