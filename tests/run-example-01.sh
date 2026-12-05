#!/usr/bin/env bash
# Runs example 01's scripts in order against a SQL Server instance and checks that the
# rowversion-based update keeps Demo.Destination in step with Demo.Source.
#
# Usage: tests/run-example-01.sh            (needs SQLCMD and SA_PASSWORD in the environment)
#   SQLCMD       path to sqlcmd (e.g. /opt/mssql-tools18/bin/sqlcmd)
#   SQL_SERVER   server to connect to (default localhost)
#   SA_PASSWORD  sa password of that throwaway instance
#
# Point it only at a throwaway instance: it drops and recreates the AdventureWorks2022
# database there (tests/stub-adventureworks.sql), so it can be run again on the same instance.
set -euo pipefail

: "${SQLCMD:?set SQLCMD to the path of sqlcmd (e.g. /opt/mssql-tools18/bin/sqlcmd)}"
: "${SA_PASSWORD:?set SA_PASSWORD to the sa password of the throwaway SQL Server instance}"

example="example/example-01-using-sql-scripts-to-update-table"
server="${SQL_SERVER:-localhost}"

sql() { "$SQLCMD" -C -b -S "$server" -U sa -P "$SA_PASSWORD" "$@"; }
scalar() { sql -h -1 -W -Q "SET NOCOUNT ON; $1" | tr -d '\r' | head -n 1; }

expect() {
    local what="$1" expected="$2" actual="$3"
    if [[ "$actual" != "$expected" ]]; then
        echo "FAIL: $what: expected '$expected', got '$actual'" >&2
        exit 1
    fi
    echo "ok: $what = $actual"
}

source_count="SELECT COUNT(*) FROM AdventureWorks2022.Demo.Source"
dest_count="SELECT COUNT(*) FROM AdventureWorks2022.Demo.Destination"
# Rows whose content differs between the two tables, counted from both sides, ignoring the version
# columns. After step 3 that is 5: Source has the new row plus the two retitled Crystal rows, and
# Destination still has the two old Crystal rows.
diff_count="SELECT COUNT(*) FROM (
    (SELECT BusinessEntityID, Title, FirstName, LastName, rowguid FROM AdventureWorks2022.Demo.Source
     EXCEPT
     SELECT BusinessEntityID, Title, FirstName, LastName, rowguid FROM AdventureWorks2022.Demo.Destination)
    UNION ALL
    (SELECT BusinessEntityID, Title, FirstName, LastName, rowguid FROM AdventureWorks2022.Demo.Destination
     EXCEPT
     SELECT BusinessEntityID, Title, FirstName, LastName, rowguid FROM AdventureWorks2022.Demo.Source)
) AS d"
# Source rows whose copy in Destination is missing or carries an older SourceVersion.
stale_count="SELECT COUNT(*) FROM AdventureWorks2022.Demo.Source AS s
    LEFT JOIN AdventureWorks2022.Demo.Destination AS d ON d.rowguid = s.rowguid
    WHERE d.rowguid IS NULL OR d.SourceVersion <> CONVERT(binary(8), s.Version)"

# SQL Server takes several seconds to accept logins after its container starts; wait up to
# about 60 seconds rather than failing on the first script.
for attempt in $(seq 1 30); do
    if sql -Q "SELECT 1" > /dev/null 2>&1; then
        break
    fi
    if [[ "$attempt" -eq 30 ]]; then
        echo "FAIL: SQL Server at '$server' did not accept a login within 60 seconds" >&2
        exit 1
    fi
    sleep 2
done

sql -i tests/stub-adventureworks.sql

sql -i "$example/1 - Setup.sql"
expect "destination rows after setup" 0 "$(scalar "$dest_count")"
expect "primary keys on the Demo tables" 2 \
    "$(scalar "SELECT COUNT(*) FROM AdventureWorks2022.sys.key_constraints k JOIN AdventureWorks2022.sys.schemas s ON s.schema_id = k.schema_id WHERE s.name = 'Demo' AND k.type = 'PK'")"

sql -i "$example/2 - Update Table.sql"
expect "destination rows after the first update" "$(scalar "$source_count")" "$(scalar "$dest_count")"
expect "rows that differ after the first update" 0 "$(scalar "$diff_count")"

sql -i "$example/3 - Modify Data.sql"
expect "rows that differ after modifying the source" 5 "$(scalar "$diff_count")"

# Step 4 tells the reader to run step 2 again.
sql -i "$example/2 - Update Table.sql"
expect "destination rows after the second update" "$(scalar "$source_count")" "$(scalar "$dest_count")"
expect "rows that differ after the second update" 0 "$(scalar "$diff_count")"
expect "Crystal rows still without a title" 0 \
    "$(scalar "SELECT COUNT(*) FROM AdventureWorks2022.Demo.Destination WHERE FirstName = 'Crystal' AND Title IS NULL")"
expect "destination rows whose SourceVersion lags the source" 0 "$(scalar "$stale_count")"

# The ReadMe says step 3 can be run again: a second run must add another distinct person
# and update the Crystal rows again (new rowversions), and step 2 must copy both changes.
versions_before="$(scalar "SELECT STRING_AGG(CONVERT(varchar(20), SourceVersion, 1), ',') WITHIN GROUP (ORDER BY rowguid) FROM AdventureWorks2022.Demo.Destination WHERE FirstName = 'Crystal'")"
sql -i "$example/3 - Modify Data.sql"
expect "duplicate BusinessEntityIDs after modifying the source twice" 0 \
    "$(scalar "SELECT COUNT(*) - COUNT(DISTINCT BusinessEntityID) FROM AdventureWorks2022.Demo.Source")"
expect "rows that differ after modifying the source twice" 1 "$(scalar "$diff_count")"
expect "destination rows whose SourceVersion lags the source after modifying it twice" 3 "$(scalar "$stale_count")"
sql -i "$example/2 - Update Table.sql"
expect "destination rows after the third update" "$(scalar "$source_count")" "$(scalar "$dest_count")"
expect "rows that differ after the third update" 0 "$(scalar "$diff_count")"
expect "destination rows whose SourceVersion lags the source after the third update" 0 "$(scalar "$stale_count")"
versions_after="$(scalar "SELECT STRING_AGG(CONVERT(varchar(20), SourceVersion, 1), ',') WITHIN GROUP (ORDER BY rowguid) FROM AdventureWorks2022.Demo.Destination WHERE FirstName = 'Crystal'")"
if [[ "$versions_after" == "$versions_before" ]]; then
    echo "FAIL: the second run of step 3 did not give the Crystal rows new versions ($versions_after)" >&2
    exit 1
fi
echo "ok: Crystal rows have new versions after the second run of step 3"

# The ReadMe also invites deleting source rows: step 2 must remove them from Destination.
sql -Q "SET NOCOUNT ON; DELETE FROM AdventureWorks2022.Demo.Source WHERE LastName = 'Doe'"
expect "Doe rows left in the destination before the delete is copied" 2 \
    "$(scalar "SELECT COUNT(*) FROM AdventureWorks2022.Demo.Destination WHERE LastName = 'Doe'")"
sql -i "$example/2 - Update Table.sql"
expect "Doe rows left in the destination after the fourth update" 0 \
    "$(scalar "SELECT COUNT(*) FROM AdventureWorks2022.Demo.Destination WHERE LastName = 'Doe'")"
expect "destination rows after the fourth update" "$(scalar "$source_count")" "$(scalar "$dest_count")"
expect "rows that differ after the fourth update" 0 "$(scalar "$diff_count")"

# The ReadMe's "Why @UpperBound?" paragraph: a row written by a transaction that is still open
# while step 2 runs must not be skipped for good. The lost update shows only under row
# versioning (READ_COMMITTED_SNAPSHOT ON, the Azure SQL Database default); under the default
# locking READ COMMITTED step 2 just waits for the open transaction. So turn it on here.
dbscalar() { sql -d AdventureWorks2022 -h -1 -W -Q "SET NOCOUNT ON; $1" | tr -d '\r' | head -n 1; }
sql -Q "ALTER DATABASE AdventureWorks2022 SET READ_COMMITTED_SNAPSHOT ON WITH ROLLBACK IMMEDIATE"
first_id="$(dbscalar "SELECT MIN(BusinessEntityID) FROM Demo.Source")"
# Transaction A updates a row (taking the lower rowversion) and stays open for 15 seconds.
sql -d AdventureWorks2022 -Q "SET NOCOUNT ON; BEGIN TRANSACTION;
    UPDATE Demo.Source SET Title = 'Open' WHERE BusinessEntityID = $first_id;
    WAITFOR DELAY '00:00:15'; COMMIT TRANSACTION;" > /dev/null &
open_tx_pid=$!
for attempt in $(seq 1 50); do
    if [[ "$(dbscalar "SELECT CASE WHEN MIN_ACTIVE_ROWVERSION() <= @@DBTS THEN 1 ELSE 0 END")" == 1 ]]; then
        break
    fi
    if [[ "$attempt" -eq 50 ]]; then
        echo "FAIL: transaction A did not start within 10 seconds" >&2
        exit 1
    fi
    sleep 0.2
done
# Transaction B inserts a row (a higher rowversion) and commits while A is still open.
sql -d AdventureWorks2022 -Q "SET NOCOUNT ON; INSERT INTO Demo.Source
    (BusinessEntityID, PersonType, NameStyle, Title, FirstName, MiddleName, LastName, Suffix,
     EmailPromotion, AdditionalContactInfo, Demographics, ModifiedDate, rowguid)
    SELECT MAX(BusinessEntityID) + 1, 'EM', 0, 'Mr.', 'Committed', NULL, 'WhileOpen', NULL,
     2, NULL, NULL, GETDATE(), NEWID() FROM Demo.Source"
sql -i "$example/2 - Update Table.sql" > /dev/null
expect "rows copied at or above MIN_ACTIVE_ROWVERSION() while A is open" 0 \
    "$(scalar "SELECT COUNT(*) FROM AdventureWorks2022.Demo.Destination WHERE LastName = 'WhileOpen'")"
wait "$open_tx_pid"
sql -i "$example/2 - Update Table.sql" > /dev/null
expect "title of A's row once A has committed and step 2 ran again" Open \
    "$(scalar "SELECT Title FROM AdventureWorks2022.Demo.Destination WHERE BusinessEntityID = $first_id")"
expect "B's row once step 2 ran again" 1 \
    "$(scalar "SELECT COUNT(*) FROM AdventureWorks2022.Demo.Destination WHERE LastName = 'WhileOpen'")"
expect "rows that differ after the open-transaction run" 0 "$(scalar "$diff_count")"
expect "destination rows whose SourceVersion lags the source after the open-transaction run" 0 "$(scalar "$stale_count")"
sql -Q "ALTER DATABASE AdventureWorks2022 SET READ_COMMITTED_SNAPSHOT OFF WITH ROLLBACK IMMEDIATE"

# Step 2 runs in one transaction: when it fails part-way (here an insert into Destination fails
# after the updated rows' old copies were deleted), Destination must be left as it was.
sql -d AdventureWorks2022 -Q "CREATE TRIGGER Demo.FailDestinationInsert ON Demo.Destination AFTER INSERT
    AS THROW 50000, 'test: insert into Demo.Destination failed', 1;"
sql -Q "SET NOCOUNT ON; UPDATE AdventureWorks2022.Demo.Source SET ModifiedDate = GETDATE() WHERE FirstName = 'Crystal'"
rows_before_failure="$(scalar "$dest_count")"
if sql -i "$example/2 - Update Table.sql" > /dev/null 2>&1; then
    echo "FAIL: step 2 succeeded although inserts into Demo.Destination fail" >&2
    exit 1
fi
echo "ok: step 2 fails when an insert into Demo.Destination fails"
expect "destination rows after the failed update" "$rows_before_failure" "$(scalar "$dest_count")"
sql -d AdventureWorks2022 -Q "DROP TRIGGER Demo.FailDestinationInsert"
sql -i "$example/2 - Update Table.sql" > /dev/null
expect "rows that differ after the update following the failure" 0 "$(scalar "$diff_count")"
expect "destination rows whose SourceVersion lags the source after the update following the failure" 0 "$(scalar "$stale_count")"

# Step 2 must read Demo.Source once. Another session that updates (and commits) a row while
# step 2 is between deleting the destination's old copies and inserting the new ones must not
# make that row disappear from Demo.Destination: the run may leave it stale, never missing.
# Default locking READ COMMITTED here: step 2's reads of Demo.Source do not block the writer.
# Hold step 2 open just before its insert with a copy of the script that waits there.
paused_step2="$(mktemp)"
sed "/^-- Add missing records/i WAITFOR DELAY '00:00:06';" "$example/2 - Update Table.sql" > "$paused_step2"
if [[ "$(grep -c "^WAITFOR DELAY" "$paused_step2")" != 1 ]]; then
    echo "FAIL: could not find the '-- Add missing records' line in step 2 to pause before" >&2
    exit 1
fi
sql -Q "SET NOCOUNT ON; UPDATE AdventureWorks2022.Demo.Source SET Title = 'One' WHERE BusinessEntityID = $first_id"
sql -i "$paused_step2" > /dev/null &
paused_pid=$!
for attempt in $(seq 1 50); do
    if [[ "$(scalar "SELECT COUNT(*) FROM sys.dm_exec_requests WHERE wait_type = 'WAITFOR'")" == 1 ]]; then
        break
    fi
    if [[ "$attempt" -eq 50 ]]; then
        echo "FAIL: the paused step 2 did not reach its WAITFOR within 10 seconds" >&2
        exit 1
    fi
    sleep 0.2
done
sql -Q "SET NOCOUNT ON; UPDATE AdventureWorks2022.Demo.Source SET Title = 'Two' WHERE BusinessEntityID = $first_id"
wait "$paused_pid"
rm -f "$paused_step2"
expect "copies of a row updated while step 2 was between its delete and insert" 1     "$(scalar "SELECT COUNT(*) FROM AdventureWorks2022.Demo.Destination WHERE BusinessEntityID = $first_id")"
expect "destination rows after the update with a concurrent write" "$(scalar "$source_count")" "$(scalar "$dest_count")"
sql -i "$example/2 - Update Table.sql" > /dev/null
expect "title of that row once step 2 ran again" Two     "$(scalar "SELECT Title FROM AdventureWorks2022.Demo.Destination WHERE BusinessEntityID = $first_id")"
expect "rows that differ after the run following the concurrent write" 0 "$(scalar "$diff_count")"
expect "destination rows whose SourceVersion lags the source after the run following the concurrent write" 0 "$(scalar "$stale_count")"

sql -i "$example/5 - Teardown.sql"
expect "Demo schema after teardown" 0 \
    "$(scalar "SELECT COUNT(*) FROM AdventureWorks2022.sys.schemas WHERE name = 'Demo'")"

echo "example 01: all checks passed"
