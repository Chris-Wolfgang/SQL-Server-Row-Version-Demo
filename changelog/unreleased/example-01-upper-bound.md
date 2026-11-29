type: fix

Run the example 1 update script in one transaction and copy only rows below `MIN_ACTIVE_ROWVERSION()`, so a row written by a transaction still open during a run is no longer skipped for good.
