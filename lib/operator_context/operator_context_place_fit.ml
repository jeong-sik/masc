(* See the interface. *)

type position =
  { latitude : float
  ; longitude : float
  ; accuracy_m : float
  }

type position_error =
  | Latitude_out_of_range
  | Longitude_out_of_range
  | Accuracy_out_of_range

let accuracy_in_range accuracy_m = Float.is_finite accuracy_m && accuracy_m >= 0.0

let position ~latitude ~longitude ~accuracy_m =
  if not (Operator_context_places.latitude_in_range latitude)
  then Error Latitude_out_of_range
  else if not (Operator_context_places.longitude_in_range longitude)
  then Error Longitude_out_of_range
  else if not (accuracy_in_range accuracy_m)
  then Error Accuracy_out_of_range
  else Ok { latitude; longitude; accuracy_m }
;;

type fit =
  | Inside
  | Overlapping
  | Outside

type digest = string

let digest_hex_length = 64

let digest (place : Operator_context_places.place) =
  (* Hex floats are exact, so equal places give equal text. *)
  Printf.sprintf "%h %h %h" place.latitude place.longitude place.radius_m
  |> Digestif.SHA256.digest_string
  |> Digestif.SHA256.to_hex
;;

let digest_to_hex digest = digest

let digest_of_hex text =
  let lower_hex = function
    | '0' .. '9' | 'a' .. 'f' -> true
    | (_ : char) -> false
  in
  if String.length text = digest_hex_length && String.for_all lower_hex text
  then Some text
  else None
;;

type judged_place =
  { name : string
  ; place_digest : digest
  }

type judgement =
  { fits : (judged_place * fit) list
  ; accuracy_m : float
  }

(* IUGG mean Earth radius, R1. *)
let earth_mean_radius_m = 6_371_008.8
let radians degrees = degrees *. Float.pi /. 180.0

let distance_m (position : position) (place : Operator_context_places.place) =
  let latitude_from = radians position.latitude in
  let latitude_to = radians place.latitude in
  let half_latitude = (latitude_to -. latitude_from) /. 2.0 in
  let half_longitude = radians (place.longitude -. position.longitude) /. 2.0 in
  let haversine =
    (sin half_latitude *. sin half_latitude)
    +. (cos latitude_from *. cos latitude_to *. sin half_longitude *. sin half_longitude)
  in
  (* Rounding can carry the haversine just past 1 for points opposite each
     other, where asin is not defined. *)
  2.0 *. earth_mean_radius_m *. asin (sqrt (Float.min 1.0 haversine))
;;

let fit_of position (place : Operator_context_places.place) =
  let distance = distance_m position place in
  if distance +. position.accuracy_m <= place.radius_m
  then Inside
  else if distance -. position.accuracy_m <= place.radius_m
  then Overlapping
  else Outside
;;

let judge places position =
  { fits =
      List.map
        (fun (place : Operator_context_places.place) ->
          { name = place.name; place_digest = digest place }, fit_of position place)
        places
  ; accuracy_m = position.accuracy_m
  }
;;

let place_name_shaped name =
  (not (String.equal name "")) && String.equal (String.trim name) name && String.is_valid_utf_8 name
;;

let stored_judgement ~fits ~accuracy_m =
  if accuracy_in_range accuracy_m && List.for_all (fun (name, (_ : digest), (_ : fit)) -> place_name_shaped name) fits
  then
    Some
      { fits = List.map (fun (name, place_digest, fit) -> { name; place_digest }, fit) fits
      ; accuracy_m
      }
  else None
;;

let same_fit left right =
  match left, right with
  | Inside, Inside | Overlapping, Overlapping | Outside, Outside -> true
  | Inside, (Overlapping | Outside)
  | Overlapping, (Inside | Outside)
  | Outside, (Inside | Overlapping) -> false
;;

let same_fits left right =
  List.equal
    (fun (left_place, left_fit) (right_place, right_fit) ->
      String.equal left_place.name right_place.name
      && String.equal left_place.place_digest right_place.place_digest
      && same_fit left_fit right_fit)
    left.fits right.fits
;;

type read =
  | Judged of fit
  | Not_judged_changed
  | Not_judged_new

let read judgement places =
  List.map
    (fun (place : Operator_context_places.place) ->
      let read =
        match
          List.find_opt (fun (judged, _) -> String.equal judged.name place.name) judgement.fits
        with
        | None -> Not_judged_new
        | Some (judged, fit) ->
          if String.equal judged.place_digest (digest place) then Judged fit else Not_judged_changed
      in
      place.name, read)
    places
;;
