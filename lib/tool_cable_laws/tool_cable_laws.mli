
val app : 'a1 list -> 'a1 list -> 'a1 list

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val member : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool

type ('k, 'j) cable_source =
| From_tool_input of 'k * 'j option
| From_elsewhere

type 'k cable_target =
| To_tool_run of 'k
| To_elsewhere

type ('k, 'j) cable = { cable_from : ('k, 'j) cable_source;
                        cable_to : 'k cable_target }

type ('k, 'j) refusal =
| Tool_input_elsewhere of 'k
| Tool_run_other_input of 'k
| Tool_input_unjudged of 'k
| Tool_judge_unknown of 'k * 'j
| Tool_input_twice of 'k

val carried : ('a1, 'a2) cable -> 'a1 list

val jack_refusals :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) cable -> ('a1, 'a2) refusal list

val judge_refusals :
  ('a2 -> 'a2 -> bool) -> 'a2 list -> ('a1, 'a2) cable -> ('a1, 'a2) refusal
  list

val repeat_refusals :
  ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1, 'a2) cable -> ('a1, 'a2) refusal
  list

val check_after :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 list -> 'a2 list ->
  ('a1, 'a2) cable list -> ('a1, 'a2) refusal list

val check :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a2 list -> ('a1, 'a2)
  cable list -> ('a1, 'a2) refusal list

type ('r, 'n) verdict =
| Run_it
| Stop_it of 'r * 'n
| Ask_a_person of 'n

type ('r, 'n, 'f) judgment =
| Said of ('r, 'n) verdict
| Said_nothing of 'f

type ('c, 'j, 'e, 'b) tool_cable = { tc_id : 'c; tc_judge : 'j;
                                     tc_takes : 'e list; tc_closed : 
                                     'b option }

type ('c, 'j, 'e, 'b) reading =
| Patches_unread
| Not_wired
| Wired of ('c, 'j, 'e, 'b) tool_cable

type ('b, 'r, 'n, 'f) call_stop =
| Stop_closed of 'b
| Stop_judged of 'r * 'n
| Stop_unjudged of 'f
| Stop_path_changed
| Stop_path_unread

type ('b, 'r, 'n, 'f, 'q) taken_end =
| Runs_judged
| Asks_person of 'n
| Waits_already of 'q
| Call_stops of ('b, 'r, 'n, 'f) call_stop

type ('c, 'j, 'e, 'b, 'r, 'n, 'f, 'g, 'q) decision =
| Runs_permitted of 'g
| Gate_answers
| Asks_for_unread_patches
| Waits_unread of 'q
| Cable_answers of ('c, 'j, 'e, 'b) tool_cable
   * ('b, 'r, 'n, 'f, 'q) taken_end

val takes :
  ('a3 -> 'a3 -> bool) -> ('a1, 'a2, 'a3, 'a4) tool_cable -> 'a3 -> bool

val stopped_by_second_reading :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) ->
  ('a1, 'a2, 'a3, 'a4) tool_cable -> 'a3 -> ('a1, 'a2, 'a3, 'a4) reading ->
  ('a4, 'a5, 'a6, 'a7) call_stop option

val after_judgment :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) ->
  ('a1, 'a2, 'a3, 'a4) tool_cable -> 'a3 -> ('a5, 'a6, 'a7) judgment -> (unit
  -> ('a1, 'a2, 'a3, 'a4) reading) -> (unit -> 'a8 option) -> ('a4, 'a5, 'a6,
  'a7, 'a8) taken_end

val decide :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) ->
  (unit -> ('a1, 'a2, 'a3, 'a4) reading) -> (unit -> 'a8 option) -> (unit ->
  'a9 option) -> 'a3 -> (('a1, 'a2, 'a3, 'a4) tool_cable -> ('a5, 'a6, 'a7)
  judgment) -> (unit -> ('a1, 'a2, 'a3, 'a4) reading) -> (unit -> 'a9 option)
  -> ('a1, 'a2, 'a3, 'a4, 'a5, 'a6, 'a7, 'a8, 'a9) decision
