include Result.Syntax

module Let_syntax = struct
  let return = Result.ok
  let bind t ~f = Result.bind t f
  let map t ~f = Result.map f t
  let both = Result.product
end
