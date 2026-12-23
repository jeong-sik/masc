let rec apply cell f =
  let current = Atomic.get cell in
  if not (Atomic.compare_and_set cell current (f current)) then apply cell f
;;
