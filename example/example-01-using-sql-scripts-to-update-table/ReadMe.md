# Example 1

This project demonstrates how to identify new and updated records in a source table and upsert them into a target table using SQL Server, T-SQL scripts, and SQL Server's `rowversion` column type.

## Prerequisites

- Basic understanding of SQL and T-SQL.
- SQL Server installed on your machine or access to a SQL Server instance.
- The `AdventureWorks2022` sample database installed in your SQL Server instance. Every script starts with
  `USE AdventureWorks2022`, and the update scripts use three-part names such as
  `[AdventureWorks2022].[Demo].[Source]`. If you don't have it, you can:
  - Download `AdventureWorks2022` from [Microsoft's website](https://learn.microsoft.com/en-us/sql/samples/adventureworks-install-configure?view=sql-server-ver16).
  - Use another AdventureWorks version or another sample database of your choice. Change the database
    name (in the `USE` lines and the three-part names) as well as the table names in the scripts below.

## Disclaimer

This is a simplified example for educational purposes only. In a production 
environment, you would need to consider additional factors such as error 
handling, logging, performance optimization, and data validation.

While these scripts are designed to be used on Microsoft SQL Server, you may be able to use them on other SQL databases with minor modifications. Please refer to the documentation of your database system for compatibility details.

## How does the `rowversion` column work?

- `rowversion` is an 8-byte binary value that SQL Server assigns automatically. Each database has a
  single counter for it, shared by every table in that database that has a `rowversion` column.

- Whenever a row in such a table is inserted or updated, it is stamped with the database's next counter
  value. An `UPDATE` stamps the row even when it writes the same values back, so a new version means
  "this row was written", not necessarily "this row's data changed".

- Because the counter is database-wide, the values in one table are increasing but not consecutive and
  do not start at 1: writes to other tables use up values in between.

- Example (one table, with other tables in the database also being written to):
  - The first record is inserted and gets version `0x...07D1`.

  - The next record is inserted and gets a higher version, say `0x...07D4` (other tables used `07D2`
    and `07D3`).

  - The first record is updated and gets a higher version again, say `0x...07D9`.

  - So "which rows have a version above the last one I copied?" finds exactly the rows inserted or
    updated since then, whatever their order in the table. It cannot find deleted rows, which have no
    version left to compare.

- `@@DBTS` returns the last version used in the current database; `MIN_ACTIVE_ROWVERSION()` returns the
  lowest version that may still belong to an open transaction.

## How to Use

1. Open SQL Server Management Studio (SSMS) and connect to your SQL Server instance.

2. Open a new query window and execute the scripts in the following order:

### 1 - Setup.sql

This script sets up the database for the demo. It:
1. Creates a schema called `demo`.

2. Creates a table called `demo.Source` that is a copy of the `Person.Person` table in the `AdventureWorks` database and copies the `Person.Person` data to it.

3. Adds a primary key on `rowguid` to `demo.Source`. `SELECT ... INTO` copies the columns and data but no keys or indexes, and `rowguid` is the column the update script uses to match a source row with its copy in the destination.

4. Adds a column called `Version` of type `rowversion` to the `demo.Source` table to track changes made in the source table.

5. Creates an index on the `Version` column to optimize queries that filter or sort by this column. This isn't needed on small tables, but for larger production tables it does improve read performance.

6. Creates a table called `demo.Destination` that is a copy of the `Person.Person` table in the `AdventureWorks` database and leaves it empty.

7. Adds a primary key on `rowguid` to `demo.Destination`, so each source row can have only one copy there.

8. Adds a column called `SourceVersion` of type `BINARY(8)` to the `demo.Destination` table to store the version of the record from the source table.

9. Creates an index on the `SourceVersion` column to optimize queries that filter or sort by this column. This isn't needed on small tables, but for larger production tables it does improve read performance.

By adding a `rowversion` column to the source table, you can easily track 
which records have been added or updated since the last time you checked. 
This allows you to efficiently identify new and updated records for upserting 
into the target table.

The `SourceVersion` column in the target table stores the 
version of the record from the source table. This allows you to compare 
the version of the record in the source table with the version stored 
in the target table to determine if a record has been updated.

You can't use the `rowversion` column directly in the target table because
it is automatically updated by SQL Server whenever a record is modified. 
If you used it directly, it would always be different from the source table, 
even if the record hasn't changed. By storing the source version in a 
separate column, you can accurately track changes and perform upserts 
on the actual data changes.

### 2 - Update Table.sql

This script synchronizes the destination table with new or updated records from the source table by performing the following actions:

1. Starts a transaction, so the whole update either completes or is rolled back (with `SET XACT_ABORT ON`, any error rolls it back).

2. Gets the current maximum version number from the `demo.Destination` table and stores it in a variable called `@CurrentMaxVersion`, and stores `MIN_ACTIVE_ROWVERSION()` in `@UpperBound`. Only source rows with a version below `@UpperBound` are copied in this run (see below).

3. Reads, in one statement, the rows of `demo.Source` to copy into a temporary table `#Changes`: every row below `@UpperBound` whose `rowversion` is greater than `@CurrentMaxVersion` or that is missing from `demo.Destination`.

4. Deletes the old copies of those rows from `demo.Destination`, matching them on the tables' primary key (`rowguid`), and inserts the rows from `#Changes`.

5. Deletes any rows from `demo.Destination` whose `rowguid` is no longer in `demo.Source`, then commits the transaction.

By getting the current maximum version number in `demo.Destination`, you can identify which records have been updated in `demo.Source` since the last time you checked. By deleting these records, you are removing the old versions of the records from `demo.Destination` and allowing the next step to insert the new versions of the records.

The insert step then copies the captured records into `demo.Destination`: the new records and the updated ones just deleted. The delete step after it removes the records that are gone from the source.

Why read `demo.Source` only once? The delete and the insert are separate statements, and between them another session can update and commit a row. If each statement read `demo.Source` itself, a row the delete had just removed from `demo.Destination` could have a new version at or above `@UpperBound` by the time the insert read it, so the insert would skip it and the run would leave the row out of `demo.Destination` until the next run. Working from the one copy in `#Changes`, the run puts back every row it deleted. A row updated during the run may be copied with its earlier values; the next run copies the newer ones. So after each run every source row below `@UpperBound` is in `demo.Destination`, possibly stale, never missing.

Why `@UpperBound`? A `rowversion` is assigned when a row is written, not when its transaction commits. If transaction A updates a row (and gets, say, version 100) and is still open while transaction B updates another row (version 101) and commits, a run that copied B's row would move `@CurrentMaxVersion` to 101; when A commits, its row has version 100, below the mark, and would never be copied. `MIN_ACTIVE_ROWVERSION()` is the lowest version that may still belong to an open transaction, so stopping just below it leaves B's row for the next run, by which time A has committed and both rows are copied.

What you see while A is open depends on the database's isolation settings:

- Under SQL Server's default `READ COMMITTED` (locking, `READ_COMMITTED_SNAPSHOT OFF`), the update script waits: its reads of `demo.Source` block on A's row lock until A commits or rolls back. When it then continues it still copies neither A's nor B's row, because both are at or above the `@UpperBound` it read at the start; the next run copies both.
- Under row versioning (`READ_COMMITTED_SNAPSHOT ON`, the Azure SQL Database default, or snapshot isolation), the script does not wait: it reads the last committed data and returns at once. This is where `@UpperBound` matters most. Without it, the run would copy B's row and A's update would be lost for good.

The last step handles deletes. `rowversion` cannot detect them: a deleted row is simply gone, with no version left to compare, so the script compares the keys of the two tables instead. That reads every key of both tables on each run, which is fine for this demo but grows with the table. In a production system you would usually record deletes instead, for example with a soft-delete flag (an update, so it gets a new `rowversion`), a trigger that writes deleted keys to a tombstone table, or SQL Server Change Tracking.

### 3 - Modify Data.sql

This script simulates changes in the source table: it inserts a new person (Jane Doe, with the next free `BusinessEntityID`) and updates every person named Crystal (sets the title to `Ms.` and stamps `ModifiedDate`). Each run makes a new change, so you can run the script multiple times to see how the data changes in the source table.  You can also experiment with different types of changes, such as inserting new records, updating existing records, or deleting records (for example `DELETE FROM Demo.Source WHERE LastName = 'Doe'`).

Once you are done making changes to the source table, rerun the script `2 - Update Table.sql` to see how the changes are reflected in the target table.

### 4 - Run Update Table Again.sql

This is just a placeholder script to remind you to run the `2 - Update Table.sql` script again after making changes to the source table.

### 5 - Teardown.sql

This script cleans up the database by:

1. Dropping the indexes on both `demo.Source` and `demo.Destination` tables.
2. Dropping `demo.Source` and `demo.Destination` tables.
3. Dropping the `demo` schema.

