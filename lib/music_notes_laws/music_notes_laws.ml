
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y

(** val length : 'a1 list -> int **)

let length x =
  let rec length0 = function
  | [] -> 0
  | _ :: l' -> Stdlib.Int.succ (length0 l')
  in length0 x

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

(** val add : int -> int -> int **)

let rec add = (+)

(** val mul : int -> int -> int **)

let rec mul = ( * )

(** val sub : int -> int -> int **)

let rec sub = fun n m -> Stdlib.max 0 (n-m)

module Nat =
 struct
 end

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

type message =
| Strikes of int * int
| Lifts of int
| Lifts_all
| Silences
| Sets of int * int
| Resets
| Takes_bank of int
| Takes_program of int
| Presses of int
| Bends of int * int
| Says_nothing

(** val drum_line : int **)

let drum_line =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ 0))))))))

(** val half : int **)

let half =
  mul (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    0)))))))) (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ 0))))))))

(** val most : int **)

let most =
  add
    (mul (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0)))))))))))
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0))))))))))))
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ 0))))))

(** val lift_kind : int **)

let lift_kind =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    0)))))))

(** val strike_kind : int **)

let strike_kind =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ 0))))))))

(** val control_kind : int **)

let control_kind =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0))))))))))

(** val program_kind : int **)

let program_kind =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    0)))))))))))

(** val pressure_kind : int **)

let pressure_kind =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ 0))))))))))))

(** val wheel_kind : int **)

let wheel_kind =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ 0)))))))))))))

(** val bank_control : int **)

let bank_control =
  0

(** val vibrato_control : int **)

let vibrato_control =
  Stdlib.Int.succ 0

(** val data_control : int **)

let data_control =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ 0)))))

(** val volume_control : int **)

let volume_control =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0))))))

(** val pan_control : int **)

let pan_control =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ 0)))))))))

(** val expression_control : int **)

let expression_control =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0))))))))))

(** val fine_data_control : int **)

let fine_data_control =
  add
    (mul (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ 0)))))) (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ 0)))))))
    (Stdlib.Int.succ (Stdlib.Int.succ 0))

(** val pedal_control : int **)

let pedal_control =
  mul (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    0)))))))) (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ 0))))))))

(** val fine_maker_control : int **)

let fine_maker_control =
  sub
    (mul (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ 0)))))))))) (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ 0)))))))))))
    (Stdlib.Int.succ (Stdlib.Int.succ 0))

(** val maker_control : int **)

let maker_control =
  sub
    (mul (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ 0)))))))))) (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ 0)))))))))))
    (Stdlib.Int.succ 0)

(** val fine_parameter_control : int **)

let fine_parameter_control =
  mul (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ 0)))))))))) (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ 0))))))))))

(** val parameter_control : int **)

let parameter_control =
  add
    (mul (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ 0)))))))))) (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ 0)))))))))))
    (Stdlib.Int.succ 0)

(** val silence_control : int **)

let silence_control =
  mul (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    0)))))))))))) (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0))))))))))

(** val reset_control : int **)

let reset_control =
  mul (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0)))))))))))
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0)))))))))))

(** val lift_all_control : int **)

let lift_all_control =
  add
    (mul (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0)))))))))))
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0))))))))))))
    (Stdlib.Int.succ (Stdlib.Int.succ 0))

(** val read_control : int -> int -> message **)

let read_control which0 value =
  if (=) which0 bank_control
  then Takes_bank value
  else if (=) which0 silence_control
       then Silences
       else if (=) which0 reset_control
            then Resets
            else if (=) which0 lift_all_control
                 then Lifts_all
                 else Sets (which0, value)

(** val read : int -> int -> int -> message **)

let read kind first second =
  if (=) kind strike_kind
  then if (=) second 0 then Lifts first else Strikes (first, second)
  else if (=) kind lift_kind
       then Lifts first
       else if (=) kind control_kind
            then read_control first second
            else if (=) kind program_kind
                 then Takes_program first
                 else if (=) kind pressure_kind
                      then Presses first
                      else if (=) kind wheel_kind
                           then Bends (first, second)
                           else Says_nothing

(** val look :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * 'a2) list -> 'a2 option **)

let look same =
  let rec look0 k = function
  | [] -> None
  | p :: l' -> let (k', v) = p in if same k k' then Some v else look0 k l'
  in look0

(** val put :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a2 -> ('a1 * 'a2) list -> ('a1 * 'a2) list **)

let put same =
  let rec put0 k v = function
  | [] -> (k, v) :: []
  | p :: l' ->
    let (k', v') = p in
    if same k k' then (k, v) :: l' else (k', v') :: (put0 k v l')
  in put0

type channel = { bank : int; program : int; controls : (int * int) list;
                 pressure : int; wheel : (int * int); chosen : (int * int);
                 reach : (int * int); fine : (int * int); coarse : int }

(** val drum_bank : int **)

let drum_bank =
  add half half

(** val fresh_channel : bool -> channel **)

let fresh_channel drums =
  { bank = (if drums then drum_bank else 0); program = 0; controls =
    ((volume_control,
    (mul (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ 0)))))))))) (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
      (Stdlib.Int.succ 0)))))))))))) :: ((pan_control,
    half) :: ((expression_control, most) :: []))); pressure = 0; wheel =
    (half, 0); chosen = (most, most); reach = ((Stdlib.Int.succ
    (Stdlib.Int.succ 0)), 0); fine = (half, 0); coarse = half }

(** val with_controls : channel -> (int * int) list -> channel **)

let with_controls c l =
  { bank = c.bank; program = c.program; controls = l; pressure = c.pressure;
    wheel = c.wheel; chosen = c.chosen; reach = c.reach; fine = c.fine;
    coarse = c.coarse }

(** val with_sound : channel -> int -> int -> channel **)

let with_sound c b p =
  { bank = b; program = p; controls = c.controls; pressure = c.pressure;
    wheel = c.wheel; chosen = c.chosen; reach = c.reach; fine = c.fine;
    coarse = c.coarse }

(** val with_touch : channel -> int -> (int * int) -> channel **)

let with_touch c p w =
  { bank = c.bank; program = c.program; controls = c.controls; pressure = p;
    wheel = w; chosen = c.chosen; reach = c.reach; fine = c.fine; coarse =
    c.coarse }

(** val with_chosen : channel -> (int * int) -> channel **)

let with_chosen c p =
  { bank = c.bank; program = c.program; controls = c.controls; pressure =
    c.pressure; wheel = c.wheel; chosen = p; reach = c.reach; fine = c.fine;
    coarse = c.coarse }

(** val with_tuning :
    channel -> (int * int) -> (int * int) -> int -> channel **)

let with_tuning c r f s =
  { bank = c.bank; program = c.program; controls = c.controls; pressure =
    c.pressure; wheel = c.wheel; chosen = c.chosen; reach = r; fine = f;
    coarse = s }

(** val pedal : channel -> bool **)

let pedal c =
  match look (=) pedal_control c.controls with
  | Some value -> (<=) half value
  | None -> false

(** val enter : channel -> bool -> int -> channel **)

let enter c coarsely value =
  let (n, n0) = c.chosen in
  ((fun fO fS n -> if n=0 then fO () else fS (n-1))
     (fun _ ->
     (fun fO fS n -> if n=0 then fO () else fS (n-1))
       (fun _ ->
       with_tuning c
         (if coarsely then (value, (snd c.reach)) else ((fst c.reach), value))
         c.fine c.coarse)
       (fun n1 ->
       (fun fO fS n -> if n=0 then fO () else fS (n-1))
         (fun _ ->
         with_tuning c c.reach
           (if coarsely then (value, (snd c.fine)) else ((fst c.fine), value))
           c.coarse)
         (fun n2 ->
         (fun fO fS n -> if n=0 then fO () else fS (n-1))
           (fun _ ->
           if coarsely then with_tuning c c.reach c.fine value else c)
           (fun _ -> c)
           n2)
         n1)
       n0)
     (fun _ -> c)
     n)

(** val set_control : channel -> int -> int -> channel **)

let set_control c which0 value =
  let c0 = with_controls c (put (=) which0 value c.controls) in
  if (=) which0 parameter_control
  then with_chosen c0 (value, (snd c0.chosen))
  else if (=) which0 fine_parameter_control
       then with_chosen c0 ((fst c0.chosen), value)
       else if (||) ((=) which0 maker_control) ((=) which0 fine_maker_control)
            then with_chosen c0 (most, most)
            else if (=) which0 data_control
                 then enter c0 true value
                 else if (=) which0 fine_data_control
                      then enter c0 false value
                      else c0

(** val reset : channel -> channel **)

let reset c =
  let c0 =
    with_controls c
      (put (=) vibrato_control 0
        (put (=) expression_control most (put (=) pedal_control 0 c.controls)))
  in
  with_chosen (with_touch c0 0 (half, 0)) (most, most)

(** val tuned : channel -> int -> int **)

let tuned c key0 =
  let moved0 = sub (add key0 c.coarse) half in
  if (<=) moved0 most then moved0 else most

type line = int * int

(** val same_line : line -> line -> bool **)

let same_line a b =
  (&&) ((=) (fst a) (fst b)) ((=) (snd a) (snd b))

type life =
| Held
| Kept
| Falling of int

type note = { number : int; home : line; key : int; class0 : int;
              fades : int; now : life }

type recording = { which : int; its_class : int; its_fades : int }

type instruments = { takes : (int -> int -> int -> int -> recording list);
                     cut_fades : int }

type state = { channels : (line * channel) list; notes : note list;
               next_number : int }

(** val silence : state **)

let silence =
  { channels = []; notes = []; next_number = 0 }

(** val channel_of : state -> line -> channel **)

let channel_of s l =
  match look same_line l s.channels with
  | Some c -> c
  | None -> fresh_channel ((=) (snd l) drum_line)

type order =
| Moves of line * channel
| Begin of int * line * int * int * int * int
| Let_go of int
| Cut_off of int
| End of int

type turn =
| Stays of life
| Falls of int
| Is_cut of int
| Is_over

(** val with_life : note -> life -> note **)

let with_life n l =
  { number = n.number; home = n.home; key = n.key; class0 = n.class0; fades =
    n.fades; now = l }

(** val cut_short : note -> int -> note **)

let cut_short n remains =
  { number = n.number; home = n.home; key = n.key; class0 = 0; fades =
    n.fades; now = (Falling remains) }

(** val says : note -> turn -> order list **)

let says n = function
| Stays _ -> []
| Falls _ -> (Let_go n.number) :: []
| Is_cut _ -> (Cut_off n.number) :: []
| Is_over -> (End n.number) :: []

(** val becomes : note -> turn -> note list **)

let becomes n = function
| Stays l -> (with_life n l) :: []
| Falls remains -> (with_life n (Falling remains)) :: []
| Is_cut remains -> (cut_short n remains) :: []
| Is_over -> []

(** val turn_all : (note -> turn) -> note list -> order list * note list **)

let rec turn_all f = function
| [] -> ([], [])
| n :: rest ->
  let (orders, others) = turn_all f rest in
  ((app (says n (f n)) orders), (app (becomes n (f n)) others))

(** val lifted : bool -> (note -> bool) -> note -> turn **)

let lifted down lifts n =
  match n.now with
  | Held ->
    if lifts n then if down then Stays Kept else Falls n.fades else Stays Held
  | Kept -> Stays Kept
  | Falling remains -> Stays (Falling remains)

(** val freed : line -> note -> turn **)

let freed l n =
  match n.now with
  | Held -> Stays Held
  | Kept -> if same_line l n.home then Falls n.fades else Stays Kept
  | Falling remains -> Stays (Falling remains)

(** val ends_class : int list -> note -> bool **)

let ends_class classes n =
  (&&) (negb ((=) n.class0 0)) (existsb ((=) n.class0) classes)

(** val cut : instruments -> line -> int list -> note -> turn **)

let cut i l classes n =
  if (&&) (same_line l n.home) (ends_class classes n)
  then Is_cut i.cut_fades
  else Stays n.now

(** val silenced : line -> note -> turn **)

let silenced l n =
  if same_line l n.home then Is_over else Stays n.now

(** val faded : int -> note -> turn **)

let faded frames n =
  match n.now with
  | Held -> Stays Held
  | Kept -> Stays Kept
  | Falling remains ->
    if (<=) remains frames
    then Is_over
    else Stays (Falling (sub remains frames))

(** val begin_all :
    line -> int -> int -> int -> recording list -> int -> order list * note
    list **)

let rec begin_all l struck0 sounds velocity recordings n =
  match recordings with
  | [] -> ([], [])
  | r :: rest ->
    let (orders, others) =
      begin_all l struck0 sounds velocity rest (Stdlib.Int.succ n)
    in
    (((Begin (n, l, struck0, sounds, velocity, r.which)) :: orders),
    ({ number = n; home = l; key = struck0; class0 = r.its_class; fades =
    r.its_fades; now = Held } :: others))

(** val with_notes : state -> note list -> state **)

let with_notes s ns =
  { channels = s.channels; notes = ns; next_number = s.next_number }

(** val with_channel : state -> line -> channel -> state **)

let with_channel s l c =
  { channels = (put same_line l c s.channels); notes = s.notes; next_number =
    s.next_number }

(** val meet : line -> state -> order list * state **)

let meet l s =
  match look same_line l s.channels with
  | Some _ -> ([], s)
  | None ->
    let c = channel_of s l in (((Moves (l, c)) :: []), (with_channel s l c))

(** val turned : (note -> turn) -> state -> order list * state **)

let turned f s =
  let (orders, ns) = turn_all f s.notes in (orders, (with_notes s ns))

(** val moved : line -> channel -> state -> order list * state **)

let moved l c s =
  let s0 = with_channel s l c in
  if pedal c
  then (((Moves (l, c)) :: []), s0)
  else let (orders, s1) = turned (freed l) s0 in
       (((Moves (l, c)) :: orders), s1)

(** val on_key : line -> int -> note -> bool **)

let on_key l k n =
  (&&) (same_line l n.home) ((=) k n.key)

(** val struck :
    instruments -> line -> int -> int -> state -> order list * state **)

let struck i l k velocity s =
  let c = channel_of s l in
  let (lifting, s1) = turned (lifted (pedal c) (on_key l k)) s in
  let recordings = i.takes c.bank c.program (tuned c k) velocity in
  let (cutting, s2) =
    turned (cut i l (map (fun r -> r.its_class) recordings)) s1
  in
  let (beginning, new0) =
    begin_all l k (tuned c k) velocity recordings s.next_number
  in
  ((app lifting (app cutting beginning)), { channels = s.channels; notes =
  (app s2.notes new0); next_number =
  (add s.next_number (length recordings)) })

(** val answer :
    instruments -> line -> message -> state -> order list * state **)

let answer i l m s =
  let c = channel_of s l in
  (match m with
   | Strikes (k, velocity) -> struck i l k velocity s
   | Lifts k -> turned (lifted (pedal c) (on_key l k)) s
   | Lifts_all -> turned (lifted (pedal c) (fun n -> same_line l n.home)) s
   | Silences -> turned (silenced l) s
   | Sets (which0, value) -> moved l (set_control c which0 value) s
   | Resets -> moved l (reset c) s
   | Takes_bank value ->
     if (=) (snd l) drum_line
     then ([], s)
     else moved l (with_sound c value c.program) s
   | Takes_program value -> moved l (with_sound c c.bank value) s
   | Presses value -> moved l (with_touch c value c.wheel) s
   | Bends (low, high) -> moved l (with_touch c c.pressure (high, low)) s
   | Says_nothing -> ([], s))

(** val hear :
    instruments -> line -> message -> state -> order list * state **)

let hear i l m s =
  let (meeting, s1) = meet l s in
  let (orders, s2) = answer i l m s1 in ((app meeting orders), s2)

(** val pass : int -> state -> order list * state **)

let pass frames s =
  turned (faded frames) s

(** val no_sound : instruments **)

let no_sound =
  { takes = (fun _ _ _ _ -> { which = 0; its_class = 0; its_fades =
    0 } :: []); cut_fades = 0 }

(** val hear_silently : line -> message -> state -> state **)

let hear_silently l m s =
  snd (pass 0 (snd (hear no_sound l m s)))

(** val is_held : note -> bool **)

let is_held n =
  match n.now with
  | Held -> true
  | Kept -> false
  | Falling _ -> false

(** val is_kept : note -> bool **)

let is_kept n =
  match n.now with
  | Held -> false
  | Kept -> true
  | Falling _ -> false

(** val as_in : state -> note -> turn **)

let as_in e n =
  match n.now with
  | Held ->
    let same = on_key n.home n.key in
    if existsb (fun m -> (&&) (same m) (is_held m)) e.notes
    then Stays Held
    else if existsb (fun m -> (&&) (same m) (is_kept m)) e.notes
         then Stays Kept
         else Falls n.fades
  | Kept ->
    let same = on_key n.home n.key in
    if existsb (fun m -> (&&) (same m) (is_held m)) e.notes
    then Stays Held
    else if existsb (fun m -> (&&) (same m) (is_kept m)) e.notes
         then Stays Kept
         else Falls n.fades
  | Falling remains -> Stays (Falling remains)

(** val take_up : state -> state -> order list * state **)

let take_up e s =
  let (orders, ns) = turn_all (as_in e) s.notes in
  ((app
     (map (fun l -> Moves (l, (channel_of e l)))
       (map fst (app s.channels e.channels)))
     orders),
  { channels = e.channels; notes = ns; next_number = s.next_number })

(** val without_notes : state -> state **)

let without_notes s =
  with_notes s []

(** val stop_all : state -> order list * state **)

let stop_all s =
  turned (fun _ -> Is_over) s
