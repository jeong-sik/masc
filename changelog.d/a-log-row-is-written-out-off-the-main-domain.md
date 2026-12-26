### Performance

- A row of a dated log is turned into JSON text in the system-thread job that writes it. The server's main domain used to write the text itself, and to read it back when the log keeps its newest rows in memory, before handing the row over.
