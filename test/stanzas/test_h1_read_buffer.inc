; The HTTP/1.1 listener reads a request into transport.h1_read_buffer_size
; bytes: the dashboard's largest GraphQL GET with browser headers is served, a
; head larger than the buffer whose lines each fit is served, and a request
; line longer than the buffer is refused with 400.
(test
 (name test_h1_read_buffer)
 (modules test_h1_read_buffer)
 (libraries masc_test_deps gluten))
