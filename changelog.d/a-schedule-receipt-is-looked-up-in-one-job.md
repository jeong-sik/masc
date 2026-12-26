### Performance

- Checking whether a scheduled wake was already delivered no longer goes back to the server's main domain between files. Looking in the current and the two old locations and decoding the receipt are one job on a system thread.
