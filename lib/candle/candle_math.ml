module Laws = Candle_payout_laws

type share_rounding = Laws.share_rounding = Largest_remainder | Down
type tie_break = Name_ascending | Name_descending
type deduction_rounding = Laws.rounding = Floor | Ceil
type rounding = deduction_rounding = Floor | Ceil
type distribution = {
  share_rounding : share_rounding;
  tie_break : tie_break;
  deduction_rounding : deduction_rounding;
}
type allocation = { keeper : string; weight : int; share_milli : int; amount_milli : int }
type payout = { coefficient : int; unallocated_milli : int; allocations : allocation list }

(* See candle_math.mli. *)

open Result.Syntax

type error =
  | Negative_total
  | No_weight
  | Negative_weight of string
  | Duplicate_name of string
  | Rate_out_of_range of int
  | Negative_hours of int
  | Overflow

let error_to_string = function
  | Negative_total -> "the total is negative"
  | No_weight -> "there is no weight to share by"
  | Negative_weight name -> Printf.sprintf "the weight of %s is negative" name
  | Duplicate_name name -> Printf.sprintf "%s is named twice" name
  | Rate_out_of_range value -> Printf.sprintf "%d is outside 0..1000" value
  | Negative_hours hours -> Printf.sprintf "%d hours is negative" hours
  | Overflow -> "the final amount does not fit in an integer"
;;

let thousand = 1000
let hours_per_day = 24
let picoseconds_per_hour = 3_600_000_000_000_000L

let overdue_hours ~due ~passed_at =
  let days, picoseconds = Ptime.Span.to_d_ps (Ptime.diff passed_at due) in
  if days < 0
  then 0
  else (days * hours_per_day) + Int64.to_int (Int64.div picoseconds picoseconds_per_hour)
;;

let check_thousandths value =
  if value < 0 || value > thousand then Error (Rate_out_of_range value) else Ok ()
;;

let round_div ~rounding numerator denominator =
  let quotient, remainder = Z.div_rem numerator denominator in
  match rounding with
  | Floor -> quotient
  | Ceil -> if Z.equal remainder Z.zero then quotient else Z.succ quotient
;;

let rec first_duplicate seen = function
  | [] -> None
  | (name, _) :: rest ->
    if List.mem name seen then Some name else first_duplicate (name :: seen) rest
;;

let check_weights weights =
  match first_duplicate [] weights with
  | Some name -> Error (Duplicate_name name)
  | None ->
    (match List.find_opt (fun (_, weight) -> weight < 0) weights with
     | Some (name, _) -> Error (Negative_weight name)
     | None ->
       if List.exists (fun (_, weight) -> weight > 0) weights then Ok () else Error No_weight)
;;

(* The rules of a payout count in Rocq's own integers. Those have no largest
   value, so no product wraps, and only what a payout says has to fit an [int]. *)
let rec positive n =
  if Z.equal n Z.one
  then Laws.XH
  else (
    let half = positive (Z.shift_right n 1) in
    if Z.is_even n then Laws.XO half else Laws.XI half)
;;

let exact n =
  if n = 0
  then Laws.Z0
  else if n > 0
  then Laws.Zpos (positive (Z.of_int n))
  else Laws.Zneg (positive (Z.neg (Z.of_int n)))
;;

let rec magnitude = function
  | Laws.XH -> Z.one
  | Laws.XO half -> Z.shift_left (magnitude half) 1
  | Laws.XI half -> Z.succ (Z.shift_left (magnitude half) 1)
;;

let to_int number =
  let value =
    match number with
    | Laws.Z0 -> Z.zero
    | Laws.Zpos n -> magnitude n
    | Laws.Zneg n -> Z.neg (magnitude n)
  in
  if Z.fits_int value then Ok (Z.to_int value) else Error Overflow
;;

let rec allocations_of = function
  | [] -> Ok []
  | (one : string Laws.allocation) :: rest ->
    let* weight = to_int one.Laws.weight in
    let* share_milli = to_int one.Laws.share in
    let* amount_milli = to_int one.Laws.amount in
    let* rest = allocations_of rest in
    Ok ({ keeper = one.Laws.keeper; weight; share_milli; amount_milli } :: rest)
;;

let payout { share_rounding; tie_break; deduction_rounding } ~rate ~floor ~overdue_hours ~total weights =
  let* () = check_thousandths rate in
  let* () = check_thousandths floor in
  let* () = if overdue_hours < 0 then Error (Negative_hours overdue_hours) else Ok () in
  let* () = if total < 0 then Error Negative_total else Ok () in
  let* () = check_weights weights in
  let served_first one other =
    match tie_break with
    | Name_ascending -> String.compare one other < 0
    | Name_descending -> String.compare other one < 0
  in
  let worked_out =
    Laws.worked_out
      String.equal
      served_first
      share_rounding
      deduction_rounding
      (exact rate)
      (exact floor)
      (exact overdue_hours)
      (exact total)
      (List.map (fun (keeper, weight) -> keeper, exact weight) weights)
  in
  let* coefficient = to_int worked_out.Laws.coefficient in
  let* unallocated_milli = to_int worked_out.Laws.unallocated in
  let* allocations = allocations_of worked_out.Laws.allocations in
  Ok { coefficient; unallocated_milli; allocations }
;;
