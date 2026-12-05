USE AdventureWorks2022

-- Run the whole update as one transaction, so a failure part-way through rolls everything
-- back instead of leaving Destination without the rows it had just deleted.
SET XACT_ABORT ON;
BEGIN TRANSACTION;

-- Get the newest source version already copied to the destination (NULL when it is empty)
DECLARE @CurrentMaxVersion BINARY(8)
SELECT @CurrentMaxVersion = MAX(SourceVersion) FROM [AdventureWorks2022].[Demo].[Destination];

-- Only copy changes below the lowest version that may still belong to an open transaction.
-- A rowversion is assigned when a row is written, not when its transaction commits, so a
-- transaction still in progress can hold a lower version than one that has already
-- committed. Copying the committed row would move @CurrentMaxVersion past the open one, and
-- its row would never be picked up. Rows at or above @UpperBound are left for the next run.
DECLARE @UpperBound BINARY(8) = MIN_ACTIVE_ROWVERSION();



-- Read the rows to copy from the source ONCE: the new and updated rows (version above
-- @CurrentMaxVersion) and any row missing from the destination, all below @UpperBound.
-- The delete and the insert below both work from this copy. If they each read Demo.Source,
-- a row updated (and committed) by another session between the two reads would be deleted
-- from the destination by the first and, now at or above @UpperBound, skipped by the second:
-- the run would leave it out of Demo.Destination until the next run.

Print 'Reading new and updated records from source'

DROP TABLE IF EXISTS #Changes;

SELECT [BusinessEntityID]
      ,[PersonType]
      ,[NameStyle]
      ,[Title]
      ,[FirstName]
      ,[MiddleName]
      ,[LastName]
      ,[Suffix]
      ,[EmailPromotion]
      ,[AdditionalContactInfo]
      ,[Demographics]
      ,[rowguid]
      ,[ModifiedDate]
      ,CONVERT(BINARY(8), Version) AS Version
	INTO #Changes
	FROM [AdventureWorks2022].[Demo].[Source]
	WHERE version < @UpperBound
	  AND (version > @CurrentMaxVersion
	       OR rowguid NOT IN (SELECT [rowguid] FROM Demo.Destination))



-- Delete the destination's old copies of the updated records

Print 'deleting records updated in source from destination';

DELETE FROM Demo.Destination WHERE rowguid IN (SELECT rowguid FROM #Changes)



-- Add missing records (new and updated records which were just deleted)
Print 'Adding new and updated records to destination' 

INSERT INTO [AdventureWorks2022].[Demo].[Destination]

SELECT [BusinessEntityID]
      ,[PersonType]
      ,[NameStyle]
      ,[Title]
      ,[FirstName]
      ,[MiddleName]
      ,[LastName]
      ,[Suffix]
      ,[EmailPromotion]
      ,[AdditionalContactInfo]
      ,[Demographics]
      ,[rowguid]
      ,[ModifiedDate]
	  ,Version
	FROM #Changes


-- Remove records that were deleted from the source. A deleted row leaves no rowversion
-- behind, so the version check above cannot find it: compare the keys of the two tables.
Print 'Deleting records from destination that were deleted from source'

DELETE FROM [AdventureWorks2022].[Demo].[Destination]
	WHERE rowguid NOT IN (SELECT [rowguid] FROM [AdventureWorks2022].[Demo].[Source])

COMMIT TRANSACTION;

DROP TABLE #Changes;
