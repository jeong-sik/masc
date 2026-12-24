let seconds = 1800
let per_day = 48
let start_of at = int_of_float (Float.floor (at /. float_of_int seconds)) * seconds
let first_of_day ~now = start_of now - ((per_day - 1) * seconds)
