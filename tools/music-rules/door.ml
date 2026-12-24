(* Numbers and refusals on their way between JavaScript and the rules. *)

module Js = Jsoo_runtime.Js

exception Not_a_number of string

let field o name = Js.get o (Js.string name)

(* A page has 32-bit integers, so [most] is asked for every number. *)
let whole ~most name v =
  let f = Js.float_of_number v in
  if Float.is_integer f && f >= 0. && f <= float_of_int most then
    int_of_float f
  else raise (Not_a_number name)

let number n = Js.number_of_float (float_of_int n)
let refuse reason = Js.obj [| ("refused", Js.string reason) |]
let out_of_range name = name ^ " is not a whole number in range"
let not_a_number name = refuse (out_of_range name)

external throw : Js.t -> 'a = "caml_throw_js_exception"

(* A page that asks with a wrong number, or leaves something out, has a mistake
   in it. It gets a JavaScript error that says so. Uncaught, an OCaml exception
   reaches the page as an array without a word. *)
let answer f =
  match f () with
  | given -> given
  | exception Not_a_number name ->
      let words = [| Js.string (out_of_range name) |] in
      throw (Js.new_obj (Js.pure_js_expr "RangeError") words)
  | exception Jsoo_runtime.Error.Exn e -> Jsoo_runtime.Error.raise_ e

let method0 f = Js.callback_with_arity 1 (fun () -> answer f)
let method1 f = Js.callback_with_arity 1 (fun a -> answer (fun () -> f a))
let method2 f = Js.callback_with_arity 2 (fun a b -> answer (fun () -> f a b))

let method3 f =
  Js.callback_with_arity 3 (fun a b c -> answer (fun () -> f a b c))

let method4 f =
  Js.callback_with_arity 4 (fun a b c d -> answer (fun () -> f a b c d))
