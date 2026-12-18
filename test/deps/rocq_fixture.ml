let registry = "proofs/demo\tMascDemo\tDemo.v\tdemo_laws\tlib/demo\t2\n"
let digest = "156d165d6fb9a7e8c98d451338f2cf4a579a7fc464cc511f5fd66dc8fc2c0297"
let files =
  [ "lib/demo/demo_laws.ml"; "lib/demo/demo_laws.mli"; "proofs/demo/Assumptions.v"
  ; "proofs/demo/Composition.v"; "proofs/demo/Demo.v"; "proofs/demo/Extract.v"
  ; "proofs/composition_report.py"; "proofs/proof_inventory.py"; "proofs/verification_report.py"; "proofs/verify.sh" ]
;;

let entry =
  [ "suite", `String "demo"; "namespace", `String "MascDemo"; "proof", `String "proofs/demo/Demo.v"
  ; "extraction", `String "lib/demo/demo_laws"; "listed", `Int 2; "closed", `Int 3 ]
;;

let receipt =
  [ "schema", `String "masc.rocq.verification.v2"; "verified_at", `Int 100
  ; "prover", `String "The Rocq Prover, version 9.3.1"; "ocaml", `String "5.3.0"; "inputs_sha256", `String digest
  ; "suites", `List [`Assoc entry] ]
;;

let report = Yojson.Safe.to_string (`Assoc receipt)

let create ~root =
  let file = Filename.concat root in
  List.iter (fun name -> Unix.mkdir (file name) 0o700)
    ["proofs"; "proofs/demo"; "lib"; "lib/demo"];
  List.iter (fun name -> Fs_compat.save_file (file name) name) files
;;
