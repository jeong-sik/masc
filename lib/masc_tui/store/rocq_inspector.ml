open Masc_tui_core
module R = Masc_tui_protocol.Wire_verification.Rocq

let explain = function
  | R.NO_REGISTRY ->
    Say.make ~ko:"서버에 Rocq 목록이 없습니다." ~en:"No Rocq registry on this server."
  | INVALID_REGISTRY ->
    Say.make ~ko:"Rocq 목록 형식을 확인하세요." ~en:"Check the Rocq registry format."
  | UNREADABLE_SOURCE ->
    Say.make ~ko:"서버가 검증 입력을 읽지 못했습니다." ~en:"The server could not read the proof inputs."
  | INVALID_REPORT ->
    Say.make ~ko:"검증 결과 파일을 확인하세요." ~en:"Check the verification report."
  | INVENTORY_CHANGED ->
    Say.make ~ko:"검증 대상 목록이 달라졌습니다." ~en:"The proof inventory has changed."
  | INPUTS_CHANGED ->
    Say.make ~ko:"검증 후 입력 파일이 달라졌습니다." ~en:"Inputs changed after verification."
;;

let show ~lang ~line observation =
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  let problem code = line `Warn (Say.resolve lang (explain code)) in
  let suite (s : R.suite) count =
    let evidence =
      match count with
      | Some n ->
        Printf.sprintf "%d %s · %d %s" n (say ~ko:"검증한 선언" ~en:"closed declarations")
          s.listed (say ~ko:"목록의 정리" ~en:"listed theorems")
      | None -> Printf.sprintf "%d %s" s.listed (say ~ko:"목록의 정리" ~en:"listed theorems")
    in
    line `Title (s.name ^ " · " ^ evidence);
    line `Normal (s.proof ^ " → " ^ s.extraction ^ ".ml")
  in
  match observation with
  | R.Unavailable code -> problem code
  | R.Not_run suites ->
    line `Warn (say ~ko:"저장된 Rocq 검증 결과가 없습니다." ~en:"No recorded Rocq run.");
    List.iter (fun s -> suite s None) suites
  | R.Stale (code, suites) ->
    problem code;
    line `Normal (say ~ko:"현재 목록만 표시합니다." ~en:"Showing the current registry only.");
    List.iter (fun s -> suite s None) suites
  | R.Verified { verified_at; prover; ocaml; inputs_sha256; results } ->
    let closed = List.fold_left (fun n (_, count) -> n + count) 0 results in
    line `Ok (Printf.sprintf "%s · %d %s · %d %s"
      (say ~ko:"Rocq 검증 입력 일치" ~en:"Rocq inputs match")
      (List.length results) (say ~ko:"묶음" ~en:"suites")
      closed (say ~ko:"검증한 선언" ~en:"closed declarations"));
    line `Normal (verified_at ^ " · " ^ prover ^ " · OCaml " ^ ocaml);
    line `Normal ("SHA-256 " ^ Agent_core_sha256.to_hex inputs_sha256);
    List.iter (fun (s, n) -> suite s (Some n)) results
;;
