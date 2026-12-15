type suite =
  { name : string
  ; namespace : string
  ; proof : string
  ; extraction : string
  ; listed : int
  }

module Names = Set.Make (String)

let lower = function 'a' .. 'z' -> true | _ -> false
let upper = function 'A' .. 'Z' -> true | _ -> false
let digit = function '0' .. '9' -> true | _ -> false

let identifier ~capital s =
  not (String.equal s "")
  && (if capital then upper else lower) s.[0]
  && String.for_all
       (fun c -> lower c || (capital && upper c) || digit c || Char.equal c '_') s
;;

let folder s =
  match String.split_on_char '/' s with
  | "lib" :: (_ :: _ as parts) -> List.for_all (identifier ~capital:false) parts
  | _ -> false
;;

let count_limit = 2_147_483_647

let descriptor (suite : suite) =
  Verification_report_laws.
    { suite_name = suite.name; logical_name = suite.namespace
    ; proof_path = suite.proof; extraction_path = suite.extraction
    ; listed = suite.listed }
;;

let valid_closed suite count =
  count >= 0 && Verification_report_laws.valid count_limit (descriptor suite, count)
;;

let make ~name ~namespace ~main ~target ~base ~listed =
  if identifier ~capital:false name
     && identifier ~capital:true namespace
     && String.ends_with ~suffix:".v" main
     && identifier ~capital:true (String.drop_last 2 main)
     && not (List.mem (String.lowercase_ascii main)
               ["assumptions.v"; "composition.v"; "extract.v"; "allassumptions.v"])
     && String.ends_with ~suffix:"_laws" base
     && identifier ~capital:false base
     && folder target && listed > 0 && listed <= count_limit
  then Ok { name; namespace; proof = "proofs/" ^ name ^ "/" ^ main;
            extraction = target ^ "/" ^ base; listed }
  else Error ()
;;

let of_fields ~name ~namespace ~proof ~extraction ~listed =
  match make ~name ~namespace ~main:(Filename.basename proof) ~target:(Filename.dirname extraction)
          ~base:(Filename.basename extraction) ~listed with
  | Ok s when String.equal s.proof proof && String.equal s.extraction extraction -> Ok s
  | Ok _ | Error () -> Error ()
;;

let row s =
  match String.split_on_char '\t' s with
  | [dir; namespace; main; base; target; n] when String.starts_with ~prefix:"proofs/" dir ->
    (match int_of_string_opt n with
     | Some listed when String.equal n (string_of_int listed) ->
       make ~name:(String.drop_first 7 dir) ~namespace ~main ~base ~target ~listed
     | None | Some _ -> Error ())
  | _ -> Error ()
;;

let unique suites =
  let rec loop dirs modules outputs = function
    | [] -> true
    | suite :: rest ->
      let base = Filename.basename suite.extraction in
      not (Names.mem suite.name dirs || Names.mem suite.namespace modules || Names.mem base outputs)
      && loop (Names.add suite.name dirs) (Names.add suite.namespace modules)
           (Names.add base outputs) rest
  in
  loop Names.empty Names.empty Names.empty suites
;;

let decode bytes =
  let source = if String.ends_with ~suffix:"\n" bytes then String.drop_last 1 bytes else bytes in
  let rec loop acc = function
    | [] -> if unique acc then Ok (List.rev acc) else Error ()
    | line :: rest ->
      (match row line with
       | Error () -> Error ()
       | Ok suite -> loop (suite :: acc) rest)
  in
  loop [] (String.split_on_char '\n' source)
;;

let registry_path = "proofs/suites.tsv"
let control_files =
  [ registry_path; "proofs/verify.sh"; "proofs/proof_inventory.py"
  ; "proofs/verification_report.py"; "proofs/composition_report.py" ]
;;

let manifest suites files =
  let observed = Names.of_list files in
  let add required suite =
    let dir = Filename.dirname suite.proof in
    let composition = dir ^ "/Composition.v" in
    let required =
      if Names.mem composition observed then Names.add composition required else required
    in
    List.fold_left (fun set path -> Names.add path set) required
      [ suite.proof; dir ^ "/Assumptions.v"; dir ^ "/Extract.v";
        suite.extraction ^ ".ml"; suite.extraction ^ ".mli" ]
  in
  let expected = List.fold_left add Names.empty suites in
  if List.is_empty suites || Names.cardinal observed <> List.length files
     || not (Names.equal observed expected)
  then Error ()
  else
    Ok (List.sort String.compare (control_files @ files))
;;
