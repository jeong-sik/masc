open Result.Syntax

type origin = Action of string | Refresh of string
type t = {
  previous : int option;
  sequence : int;
  observed_at : float;
  run_id : string;
  installation_id : string;
  output_ids : string list;
  origin : origin;
}

let to_yojson row =
  let kind, request = match row.origin with Action id -> "action", id | Refresh id -> "refresh", id in
  `Assoc ["previous", Option.fold ~none:`Null ~some:(fun seq -> `Int seq) row.previous;
          "sequence", `Int row.sequence; "observed_at", `Float row.observed_at;
          "run", `String row.run_id; "installation", `String row.installation_id;
          "outputs", `List (List.map (fun id -> `String id) row.output_ids);
          "kind", `String kind; "request", `String request]

let binding_fields = function
  | [] -> []
  | rows -> ["patchbay_output_requests", `List (List.map to_yojson rows)]

let decode = function
  | `Assoc fields ->
      (match List.sort (fun (a,_) (b,_) -> String.compare a b) fields with
       | ["installation", `String installation_id; "kind", `String kind; "observed_at", time;
          "outputs", `List names; "previous", previous; "request", `String request;
          "run", `String run_id; "sequence", `Int sequence]
         when sequence > 0 && List.for_all (fun s -> String.trim s <> "") [installation_id;run_id;request] ->
           let* origin = match kind with "action" -> Ok (Action request) | "refresh" -> Ok (Refresh request)
             | _ -> Error "unknown named output request kind" in
           let* previous = match previous with
             | `Null -> Ok None | `Int p when p > 0 && p < sequence -> Ok (Some p)
             | _ -> Error "invalid named output predecessor" in
           let* observed_at = match time with
             | `Float f when Float.is_finite f -> Ok f | `Int n -> Ok (float_of_int n)
             | _ -> Error "invalid named output commit time" in
           let rec outputs seen = function
             | [] when seen <> [] -> Ok (List.rev seen)
             | `String id :: rest when String.trim id <> "" && not (List.mem id seen) -> outputs (id::seen) rest
             | _ -> Error "invalid committed output names" in
           let+ output_ids = outputs [] names in
           {previous;sequence;observed_at;run_id;installation_id;output_ids;origin}
       | _ -> Error "invalid named output request fields")
  | _ -> Error "named output request must be an object"

let of_binding json =
  let* instance, through, fields = Lane_addon_store.binding_sequence json in
  let owns row =
    match List.assoc_opt "run_id" fields, List.assoc_opt "configuration" fields, List.assoc_opt "package" fields with
    | Some (`String run), Some (`Assoc owner), Some (`Assoc package) ->
        run=row.run_id && List.assoc_opt "id" owner=Some (`String row.installation_id)
        && (match List.assoc_opt "outputs" package with
            | Some (`Assoc ports) -> List.for_all (fun id -> List.mem_assoc id ports) row.output_ids
            | _ -> false)
    | _ -> false in
  let rec read previous acc = function
    | [] -> Ok (instance, List.rev acc)
    | value :: rest ->
        let* row = decode value in
        if not (owns row) || row.sequence > through || (previous <> None && previous <> row.previous) then
          Error "named output request disagrees with its committed binding sequence"
        else read (Some row.sequence) (row::acc) rest in
  match List.filter_map (fun (k,v) -> if k="patchbay_output_requests" then Some v else None) fields with
  | [] -> Ok (instance, [])
  | [`List (_::_ as rows)] -> read None [] rows
  | _ -> Error "invalid named output requests in Lane binding"
