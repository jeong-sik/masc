type log_error = [ `Log_error of string ]
type invalid_result = [ `Invalid_result of string ]
type invalid_binding = [ `Invalid_binding of string ]
type io_error = [ `Io_error of string ]
type t = [ log_error | invalid_result | invalid_binding | io_error ]

let message = function
  | `Log_error text | `Invalid_result text | `Invalid_binding text | `Io_error text -> text
