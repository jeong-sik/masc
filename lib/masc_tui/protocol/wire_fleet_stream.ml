open Json_decode_fields
open Wire_common
open Result.Syntax

let fleet_stream_path = "/api/v1/stream/fleet"

type fleet_stream_reading = {
  status : string;
  operator_action_required : bool;
  bootable_count : int;
  running_count : int;
  executable_count : int;
  failing_count : int;
  recovering_count : int;
  paused_count : int;
  proactive_interval_sec : int option;
}

type fleet_degradation = {
  since_unix : float;
  reason : string;
}

type fleet_stream_event =
  | Fleet_snapshot of {
      schema : int;
      revision : int;
      measured_at_unix : float;
      reading : fleet_stream_reading;
      degraded : fleet_degradation option;
    }
  | Fleet_changed of {
      revision : int;
      measured_at_unix : float;
      reading : fleet_stream_reading;
    }
  | Fleet_unavailable_snapshot of {
      schema : int;
      revision : int;
      degradation : fleet_degradation;
    }
  | Fleet_degraded of {
      revision : int;
      degradation : fleet_degradation;
    }

let decode_fleet_reading json =
  let* status = required_nonblank_string json "status" in
  let* operator_action_required =
    required_bool_field json "operator_action_required"
  in
  let* bootable_count = required_nonnegative_int_field json "bootable_count" in
  let* running_count = required_nonnegative_int_field json "running_count" in
  let* executable_count =
    required_nonnegative_int_field json "executable_count"
  in
  let* failing_count = required_nonnegative_int_field json "failing_count" in
  let* recovering_count =
    required_nonnegative_int_field json "recovering_count"
  in
  let* paused_count = required_nonnegative_int_field json "paused_count" in
  let* proactive_interval_sec =
    optional_int_field json "proactive_interval_sec"
  in
  Ok
    {
      status;
      operator_action_required;
      bootable_count;
      running_count;
      executable_count;
      failing_count;
      recovering_count;
      paused_count;
      proactive_interval_sec;
    }

let decode_degradation_fields json =
  let* since_unix = required_finite_float json "since" in
  let* reason = required_nonblank_string json "reason" in
  Ok { since_unix; reason }

let decode_fleet_stream_event json =
  (* Matches [Fleet_stream.encode] in [lib/fleet_stream/fleet_stream.ml]. *)
  let* event_name = required_nonblank_string json "event" in
  let* revision = required_int_field json "revision" in
  let* () =
    if revision < 1 then Error "fleet stream revision must be >= 1" else Ok ()
  in
  match event_name with
  | "snapshot" ->
      let* schema = required_int_field json "schema" in
      let* measured_at_unix = required_finite_float json "measured_at" in
      let* fleet_json = required_object_field json "fleet" in
      let* reading = decode_fleet_reading fleet_json in
      let* degraded =
        match optional_object_field json "degraded" with
        | Ok None -> Ok None
        | Ok (Some deg) ->
            let* d = decode_degradation_fields deg in
            Ok (Some d)
        | Error _ as err -> err
      in
      Ok (Fleet_snapshot { schema; revision; measured_at_unix; reading; degraded })
  | "changed" ->
      let* measured_at_unix = required_finite_float json "measured_at" in
      let* fleet_json = required_object_field json "fleet" in
      let* reading = decode_fleet_reading fleet_json in
      Ok (Fleet_changed { revision; measured_at_unix; reading })
  | "unavailable_snapshot" ->
      let* schema = required_int_field json "schema" in
      let* degradation = decode_degradation_fields json in
      Ok (Fleet_unavailable_snapshot { schema; revision; degradation })
  | "degraded" ->
      let* degradation = decode_degradation_fields json in
      Ok (Fleet_degraded { revision; degradation })
  | other -> Error (Printf.sprintf "unknown fleet stream event %S" other)
