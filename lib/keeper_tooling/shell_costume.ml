module Shell_gate = Masc_exec_command_gate.Shell_command_gate

type t = {
  shell : string;
  script : string;
  startup_file : bool;
}

(* Whether any stage of a lowered IR still invokes a shell.  The tap asks this
   of the dispatch result to say whether the costume came off, so it has to
   look at every stage: rewriting one costume leaves a sibling stage's
   [bash -c] exactly where it was. *)
let rec ir_keeps_a_shell (ir : Masc_exec.Shell_ir.t) =
  match ir with
  | Masc_exec.Shell_ir.Simple simple ->
    Masc_exec.Shell_invocation.names_a_shell
      (Masc_exec.Exec_program.to_string simple.Masc_exec.Shell_ir.bin)
  | Masc_exec.Shell_ir.Pipeline stages -> List.exists ir_keeps_a_shell stages
  | Masc_exec.Shell_ir.Sequence { head; tail } ->
    ir_keeps_a_shell head || List.exists (fun (_, part) -> ir_keeps_a_shell part) tail
;;

(* The reading is [Masc_exec.Shell_invocation]'s: the path judgment opens a
   shell's script by the same one, so the two cannot name different texts. *)
let of_argv argv =
  match Masc_exec.Shell_invocation.of_argv argv with
  | Masc_exec.Shell_invocation.Script { shell; script; startup_file } ->
    Some { shell; script; startup_file }
  | Masc_exec.Shell_invocation.Not_a_shell
  | Masc_exec.Shell_invocation.Shell
      ( Masc_exec.Shell_invocation.Command_string _
      | Masc_exec.Shell_invocation.Command_line _
      | Masc_exec.Shell_invocation.Command_string_among _
      | Masc_exec.Shell_invocation.Command_string_among_or_line _
      | Masc_exec.Shell_invocation.No_text ) -> None
;;

type finding =
  | Representable
  | Refused_by_policy of string
  | Outside_the_subset of Shell_gate.too_complex_reason
  | Unparsable of Shell_gate.parse_reason

let classify ~syntax_policy ~sandbox { shell = _; script; startup_file = _ } =
  match Shell_gate.decide_raw ~text:script ~syntax_policy ~sandbox with
  | Shell_gate.Allow _ -> Representable
  | Shell_gate.Reject { diagnostic; _ } -> Refused_by_policy diagnostic
  | Shell_gate.Too_complex { reason } -> Outside_the_subset reason
  | Shell_gate.Cannot_parse { reason } -> Unparsable reason
;;

let finding_tag = function
  | Representable -> "representable"
  | Refused_by_policy _ -> "refused_by_policy"
  | Outside_the_subset reason -> Shell_gate.too_complex_reason_tag reason
  | Unparsable reason -> Shell_gate.parse_reason_tag reason
;;
