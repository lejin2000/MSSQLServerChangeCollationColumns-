SET NOCOUNT ON;

-- ==================================================
-- STEP 1: Store all dependencies
-- ==================================================

-- Create temp tables to store scripts
IF OBJECT_ID('tempdb..#Dependencies') IS NOT NULL DROP TABLE #Dependencies;
CREATE TABLE #Dependencies (
    ID INT IDENTITY(1,1) PRIMARY KEY,
    DependencyType VARCHAR(50),
    DropScript NVARCHAR(MAX),
    CreateScript NVARCHAR(MAX),
    ExecutionOrder INT
);

-- ==================================================
-- STEP 2: Script out Foreign Keys
-- ==================================================

INSERT INTO #Dependencies (DependencyType, DropScript, CreateScript, ExecutionOrder)
SELECT 
    'FOREIGN_KEY',
    'ALTER TABLE ' + QUOTENAME(SCHEMA_NAME(fk.schema_id)) + '.' + QUOTENAME(OBJECT_NAME(fk.parent_object_id)) + 
    ' DROP CONSTRAINT ' + QUOTENAME(fk.name) + ';',
    'ALTER TABLE ' + QUOTENAME(SCHEMA_NAME(fk.schema_id)) + '.' + QUOTENAME(OBJECT_NAME(fk.parent_object_id)) + 
    ' ADD CONSTRAINT ' + QUOTENAME(fk.name) + ' FOREIGN KEY (' +
    STUFF((
        SELECT ',' + QUOTENAME(COL_NAME(fkc.parent_object_id, fkc.parent_column_id))
        FROM sys.foreign_key_columns AS fkc
        WHERE fkc.constraint_object_id = fk.object_id
        ORDER BY fkc.constraint_column_id
        FOR XML PATH(''), TYPE
    ).value('.', 'NVARCHAR(MAX)'), 1, 1, '') + 
    ') REFERENCES ' + QUOTENAME(SCHEMA_NAME(ref_obj.schema_id)) + '.' + QUOTENAME(OBJECT_NAME(fk.referenced_object_id)) + '(' +
    STUFF((
        SELECT ',' + QUOTENAME(COL_NAME(fkc.referenced_object_id, fkc.referenced_column_id))
        FROM sys.foreign_key_columns AS fkc
        WHERE fkc.constraint_object_id = fk.object_id
        ORDER BY fkc.constraint_column_id
        FOR XML PATH(''), TYPE
    ).value('.', 'NVARCHAR(MAX)'), 1, 1, '') + ')' +
    CASE WHEN fk.delete_referential_action = 1 THEN ' ON DELETE CASCADE' 
         WHEN fk.delete_referential_action = 2 THEN ' ON DELETE SET NULL'
         WHEN fk.delete_referential_action = 3 THEN ' ON DELETE SET DEFAULT'
         ELSE '' END +
    CASE WHEN fk.update_referential_action = 1 THEN ' ON UPDATE CASCADE'
         WHEN fk.update_referential_action = 2 THEN ' ON UPDATE SET NULL'
         WHEN fk.update_referential_action = 3 THEN ' ON UPDATE SET DEFAULT'
         ELSE '' END + ';',
    1 -- Drop FK first
FROM sys.foreign_keys AS fk
INNER JOIN sys.objects AS ref_obj ON fk.referenced_object_id = ref_obj.object_id
WHERE fk.is_disabled = 0;

-- ==================================================
-- STEP 3: Script out Indexes (Non-Clustered first)
-- ==================================================

INSERT INTO #Dependencies (DependencyType, DropScript, CreateScript, ExecutionOrder)
SELECT 
    'INDEX',
    'DROP INDEX ' + QUOTENAME(i.name) + ' ON ' + QUOTENAME(SCHEMA_NAME(t.schema_id)) + '.' + QUOTENAME(t.name) + ';',
    'CREATE ' + 
    CASE WHEN i.is_unique = 1 THEN 'UNIQUE ' ELSE '' END +
    CASE WHEN i.type = 1 THEN 'CLUSTERED ' ELSE 'NONCLUSTERED ' END +
    'INDEX ' + QUOTENAME(i.name) + ' ON ' + QUOTENAME(SCHEMA_NAME(t.schema_id)) + '.' + QUOTENAME(t.name) + ' (' +
    STUFF((
        SELECT ', ' + QUOTENAME(c.name) + 
               CASE WHEN ic.is_descending_key = 1 THEN ' DESC' ELSE ' ASC' END
        FROM sys.index_columns AS ic
        INNER JOIN sys.columns AS c ON ic.object_id = c.object_id AND ic.column_id = c.column_id
        WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 0
        ORDER BY ic.key_ordinal
        FOR XML PATH(''), TYPE
    ).value('.', 'NVARCHAR(MAX)'), 1, 2, '') + ')' +
    CASE 
        WHEN EXISTS (
            SELECT 1 FROM sys.index_columns ic2
            WHERE ic2.object_id = i.object_id AND ic2.index_id = i.index_id AND ic2.is_included_column = 1
        ) THEN ' INCLUDE (' + 
        STUFF((
            SELECT ', ' + QUOTENAME(c.name)
            FROM sys.index_columns AS ic
            INNER JOIN sys.columns AS c ON ic.object_id = c.object_id AND ic.column_id = c.column_id
            WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 1
            FOR XML PATH(''), TYPE
        ).value('.', 'NVARCHAR(MAX)'), 1, 2, '') + ')'
        ELSE ''
    END + ';',
    CASE WHEN i.type = 1 THEN 3 ELSE 2 END -- Drop non-clustered before clustered
FROM sys.indexes AS i
INNER JOIN sys.tables AS t ON i.object_id = t.object_id
WHERE i.is_primary_key = 0 
    AND i.is_unique_constraint = 0
    AND i.type IN (1, 2) -- Clustered and Non-Clustered only
    AND t.is_ms_shipped = 0;

-- ==================================================
-- STEP 4: Script out Primary Keys
-- ==================================================

INSERT INTO #Dependencies (DependencyType, DropScript, CreateScript, ExecutionOrder)
SELECT 
    'PRIMARY_KEY',
    'ALTER TABLE ' + QUOTENAME(SCHEMA_NAME(t.schema_id)) + '.' + QUOTENAME(t.name) + 
    ' DROP CONSTRAINT ' + QUOTENAME(kc.name) + ';',
    'ALTER TABLE ' + QUOTENAME(SCHEMA_NAME(t.schema_id)) + '.' + QUOTENAME(t.name) + 
    ' ADD CONSTRAINT ' + QUOTENAME(kc.name) + ' PRIMARY KEY ' +
    CASE WHEN i.type = 1 THEN 'CLUSTERED' ELSE 'NONCLUSTERED' END + ' (' +
    STUFF((
        SELECT ', ' + QUOTENAME(c.name) + 
               CASE WHEN ic.is_descending_key = 1 THEN ' DESC' ELSE ' ASC' END
        FROM sys.index_columns AS ic
        INNER JOIN sys.columns AS c ON ic.object_id = c.object_id AND ic.column_id = c.column_id
        WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id
        ORDER BY ic.key_ordinal
        FOR XML PATH(''), TYPE
    ).value('.', 'NVARCHAR(MAX)'), 1, 2, '') + ');',
    2 -- Drop PK before indexes but after FK
FROM sys.key_constraints AS kc
INNER JOIN sys.tables AS t ON kc.parent_object_id = t.object_id
INNER JOIN sys.indexes AS i ON kc.parent_object_id = i.object_id AND kc.unique_index_id = i.index_id
WHERE kc.type = 'PK';

-- ==================================================
-- STEP 5: Script out Default Constraints
-- ==================================================

INSERT INTO #Dependencies (DependencyType, DropScript, CreateScript, ExecutionOrder)
SELECT 
    'DEFAULT_CONSTRAINT',
    'ALTER TABLE ' + QUOTENAME(SCHEMA_NAME(t.schema_id)) + '.' + QUOTENAME(t.name) + 
    ' DROP CONSTRAINT ' + QUOTENAME(dc.name) + ';',
    'ALTER TABLE ' + QUOTENAME(SCHEMA_NAME(t.schema_id)) + '.' + QUOTENAME(t.name) + 
    ' ADD CONSTRAINT ' + QUOTENAME(dc.name) + ' DEFAULT ' + dc.definition + 
    ' FOR ' + QUOTENAME(c.name) + ';',
    2
FROM sys.default_constraints AS dc
INNER JOIN sys.tables AS t ON dc.parent_object_id = t.object_id
INNER JOIN sys.columns AS c ON dc.parent_object_id = c.object_id AND dc.parent_column_id = c.column_id
WHERE t.is_ms_shipped = 0;

-- ==================================================
-- STEP 6: Script out Check Constraints
-- ==================================================

INSERT INTO #Dependencies (DependencyType, DropScript, CreateScript, ExecutionOrder)
SELECT 
    'CHECK_CONSTRAINT',
    'ALTER TABLE ' + QUOTENAME(SCHEMA_NAME(t.schema_id)) + '.' + QUOTENAME(t.name) + 
    ' DROP CONSTRAINT ' + QUOTENAME(cc.name) + ';',
    'ALTER TABLE ' + QUOTENAME(SCHEMA_NAME(t.schema_id)) + '.' + QUOTENAME(t.name) + 
    ' ADD CONSTRAINT ' + QUOTENAME(cc.name) + ' CHECK ' + cc.definition + ';',
    2
FROM sys.check_constraints AS cc
INNER JOIN sys.tables AS t ON cc.parent_object_id = t.object_id
WHERE t.is_ms_shipped = 0;

-- ==================================================
-- STEP 7: Execute DROP statements
-- ==================================================

PRINT '=== DROPPING DEPENDENCIES ==='
PRINT ''

DECLARE @DropSQL NVARCHAR(MAX);
DECLARE @Type VARCHAR(50);

DECLARE drop_cursor CURSOR FOR
SELECT DependencyType, DropScript
FROM #Dependencies
ORDER BY ExecutionOrder ASC, ID ASC;

OPEN drop_cursor;
FETCH NEXT FROM drop_cursor INTO @Type, @DropSQL;

WHILE @@FETCH_STATUS = 0
BEGIN
    BEGIN TRY
        PRINT 'Dropping ' + @Type + ': ' + @DropSQL;
        EXEC sp_executesql @DropSQL;
    END TRY
    BEGIN CATCH
        PRINT 'ERROR dropping ' + @Type + ': ' + ERROR_MESSAGE();
    END CATCH
    
    FETCH NEXT FROM drop_cursor INTO @Type, @DropSQL;
END

CLOSE drop_cursor;
DEALLOCATE drop_cursor;

-- ==================================================
-- STEP 8: Change collation on affected columns
-- ==================================================

PRINT ''
PRINT '=== CHANGING COLLATION ==='
PRINT ''

-- Generate ALTER COLUMN statements for columns with different collation
DECLARE @AlterSQL NVARCHAR(MAX);
DECLARE alter_cursor CURSOR FOR
SELECT 
    'ALTER TABLE ' + QUOTENAME(SCHEMA_NAME(t.schema_id)) + '.' + QUOTENAME(t.name) + 
    ' ALTER COLUMN ' + QUOTENAME(c.name) + ' ' + 
    TYPE_NAME(c.user_type_id) + 
    CASE 
        WHEN c.max_length = -1 THEN '(MAX)'
        WHEN TYPE_NAME(c.user_type_id) IN ('nchar', 'nvarchar') 
            THEN '(' + CAST(c.max_length/2 AS VARCHAR) + ')'
        WHEN TYPE_NAME(c.user_type_id) IN ('char', 'varchar') 
            THEN '(' + CAST(c.max_length AS VARCHAR) + ')'
        ELSE ''
    END +
    ' COLLATE SQL_Latin1_General_CP1_CI_AS ' + -- Change to your target collation
    CASE WHEN c.is_nullable = 1 THEN 'NULL' ELSE 'NOT NULL' END + ';'
FROM sys.columns c
INNER JOIN sys.tables t ON t.object_id = c.object_id
WHERE c.collation_name IS NOT NULL
    AND c.collation_name != 'SQL_Latin1_General_CP1_CI_AS' -- Change to your target collation
    AND t.is_ms_shipped = 0;

OPEN alter_cursor;
FETCH NEXT FROM alter_cursor INTO @AlterSQL;

WHILE @@FETCH_STATUS = 0
BEGIN
    BEGIN TRY
        PRINT 'Altering column: ' + @AlterSQL;
        EXEC sp_executesql @AlterSQL;
    END TRY
    BEGIN CATCH
        PRINT 'ERROR altering column: ' + ERROR_MESSAGE();
    END CATCH
    
    FETCH NEXT FROM alter_cursor INTO @AlterSQL;
END

CLOSE alter_cursor;
DEALLOCATE alter_cursor;

-- ==================================================
-- STEP 9: Execute CREATE statements
-- ==================================================

PRINT ''
PRINT '=== RECREATING DEPENDENCIES ==='
PRINT ''

DECLARE @CreateSQL NVARCHAR(MAX);

DECLARE create_cursor CURSOR FOR
SELECT DependencyType, CreateScript
FROM #Dependencies
ORDER BY ExecutionOrder DESC, ID DESC; -- Reverse order for creation

OPEN create_cursor;
FETCH NEXT FROM create_cursor INTO @Type, @CreateSQL;

WHILE @@FETCH_STATUS = 0
BEGIN
    BEGIN TRY
        PRINT 'Creating ' + @Type + ': ' + @CreateSQL;
        EXEC sp_executesql @CreateSQL;
    END TRY
    BEGIN CATCH
        PRINT 'ERROR creating ' + @Type + ': ' + ERROR_MESSAGE();
    END CATCH
    
    FETCH NEXT FROM create_cursor INTO @Type, @CreateSQL;
END

CLOSE create_cursor;
DEALLOCATE create_cursor;

-- Clean up
DROP TABLE #Dependencies;

PRINT ''
PRINT '=== PROCESS COMPLETE ==='
