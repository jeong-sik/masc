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

let row s =
  match String.split_on_char '\t' s with
  | [dir; namespace; main; base; target; n]
    when String.starts_with ~prefix:"proofs/" dir
         && String.ends_with ~suffix:".v" main
         && identifier ~capital:true (String.drop_last 2 main)
         && not (List.mem (String.lowercase_ascii main)
                   ["assumptions.v"; "composition.v"; "extract.v"; "allassumptions.v"])
         && identifier ~capital:true namespace
         && String.ends_with ~suffix:"_laws" base
         && identifier ~capital:false base
         && folder target ->
    let name = String.drop_first 7 dir in
    (match int_of_string_opt n with
     | Some listed when listed > 0 && listed <= 2_147_483_647
                        && String.equal n (string_of_int listed)
                        && identifier ~capital:false name ->
       Ok { name; namespace; proof = dir ^ "/" ^ main;
            extraction = target ^ "/" ^ base; listed }
     | None | Some _ -> Error ())
  | _ -> Error ()
;;

let decode bytes =
  let source = if String.ends_with ~suffix:"\n" bytes then String.drop_last 1 bytes else bytes in
  let rec loop dirs modules outputs acc = function
    | [] -> Ok (List.rev acc)
    | line :: rest ->
      (match row line with
       | Error () -> Error ()
       | Ok suite ->
         let base = Filename.basename suite.extraction in
         if Names.mem suite.name dirs || Names.mem suite.namespace modules || Names.mem base outputs
         then Error ()
         else loop (Names.add suite.name dirs) (Names.add suite.namespace modules)
                (Names.add base outputs) (suite :: acc) rest)
  in
  loop Names.empty Names.empty Names.empty [] (String.split_on_char '\n' source)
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
    Ok (List.sort String.compare
          ("proofs/suites.tsv" :: "proofs/verify.sh" :: "proofs/proof_inventory.py"
           :: "proofs/verification_report.py" :: files))
;;
