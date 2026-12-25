### Fixed

- In Auto Judge mode, `date`, `hostname` and `printf` are answered at once only in the forms that print: `date` with `-u`, `-R`, `-I`, `-d`, `-r`, `-f`, their long names and `+FORMAT`; `hostname` with the options that print a name or an address; and `printf` with a format of plain text, `%s`, `%%`, `\n`, `\t`, `\r` and `\\`. Every other form, such as `printf '%d'` or a shortened long option, runs in the observation box where there is one, and goes to the judge elsewhere, so it takes longer there.
