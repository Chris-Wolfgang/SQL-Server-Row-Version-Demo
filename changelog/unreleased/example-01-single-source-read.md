type: fix

Example 1 step 2 reads the source rows to copy once, so a row updated by another session during a run is no longer left out of the destination until the next run.
