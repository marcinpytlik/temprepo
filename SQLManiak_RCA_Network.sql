/* RCA Part II - SQL Server 2022 FCI, 2026-12-07
   Read-only on target; run in SSMS as authorized DBA.
   Current state is NOT historical evidence. Local server time assumed CET.
   XEL scanning is opt-in to limit production I/O. */
USE master;
SET NOCOUNT ON;
SET LOCK_TIMEOUT 5000;
DECLARE @Start datetime = '20261207 08:00:00', @End datetime = '20261207 08:35:00';
DECLARE @Port int = 1520, @ReadXel bit = 0;
DECLARE @StartUtc datetime2 = CONVERT(datetime2, SWITCHOFFSET(@Start AT TIME ZONE 'Central European Standard Time', '+00:00')),
        @EndUtc datetime2 = CONVERT(datetime2, SWITCHOFFSET(@End AT TIME ZONE 'Central European Standard Time', '+00:00'));
SELECT 'N01 - CURRENT instance identity' AS Section, @@SERVERNAME AS InstanceName,
 SERVERPROPERTY('ComputerNamePhysicalNetBIOS') AS PhysicalNode, SERVERPROPERTY('IsClustered') AS IsClustered,
 SERVERPROPERTY('ErrorLogFileName') AS ErrorLogFile, SYSDATETIMEOFFSET() AS CaptureTime,
 sqlserver_start_time, cpu_count, scheduler_count, max_workers_count FROM sys.dm_os_sys_info;
SELECT 'N02 - CURRENT TCP listeners' AS Section, * FROM sys.dm_tcp_listener_states;
SELECT 'N03 - CURRENT connection distribution' AS Section, local_net_address, local_tcp_port,
 net_transport, protocol_type, encrypt_option, auth_scheme, COUNT_BIG(*) AS Connections
FROM sys.dm_exec_connections GROUP BY local_net_address, local_tcp_port, net_transport, protocol_type, encrypt_option, auth_scheme
ORDER BY Connections DESC;
SELECT 'N04 - CURRENT TCP clients' AS Section, c.client_net_address, s.host_name, s.program_name,
 COUNT_BIG(*) AS Connections, MIN(c.connect_time) AS OldestConnectTime, MAX(c.connect_time) AS NewestConnectTime
FROM sys.dm_exec_connections c LEFT JOIN sys.dm_exec_sessions s ON c.session_id=s.session_id
WHERE c.local_tcp_port=@Port GROUP BY c.client_net_address,s.host_name,s.program_name ORDER BY Connections DESC;
SELECT 'N05 - CURRENT Agent connections' AS Section, s.session_id,s.program_name,s.host_name,c.net_transport,c.client_net_address,c.local_net_address,c.local_tcp_port,c.auth_scheme,c.connect_time
FROM sys.dm_exec_sessions s JOIN sys.dm_exec_connections c ON s.session_id=c.session_id WHERE s.program_name LIKE 'SQLAgent%';
SELECT 'N06 - CURRENT scheduler state' AS Section, scheduler_id,parent_node_id,status,current_workers_count,active_workers_count,runnable_tasks_count,work_queue_count,pending_disk_io_count
FROM sys.dm_os_schedulers WHERE status='VISIBLE ONLINE';
SELECT 'N07 - CUMULATIVE waits (not incident deltas)' AS Section, wait_type,waiting_tasks_count,wait_time_ms,max_wait_time_ms,signal_wait_time_ms
FROM sys.dm_os_wait_stats WHERE wait_type IN ('THREADPOOL','SOS_SCHEDULER_YIELD','ASYNC_NETWORK_IO','PREEMPTIVE_OS_AUTHENTICATIONOPS','PREEMPTIVE_OS_ACCEPTSECURITYCONTEXT','LCK_M_S','LCK_M_X','WRITELOG') ORDER BY wait_time_ms DESC;
SELECT 'N08 - CURRENT raw performance counters (rates require deltas)' AS Section,object_name,counter_name,instance_name,cntr_value,cntr_type
FROM sys.dm_os_performance_counters WHERE RTRIM(counter_name) IN ('User Connections','Logins/sec','Logouts/sec','Connection Reset/sec','Connection resets/sec','Batch Requests/sec','Processes blocked','Blocked tasks','Threadpool Waits','Waits in progress','Waits started per second','Wait time (ms) per second')
AND (object_name NOT LIKE '%Wait Statistics%' OR instance_name LIKE '%Thread%');
PRINT 'N09 - Historical SQL and Agent logs (all retained archives)';
CREATE TABLE #Archives(ArchiveNo int, LogDate datetime, LogSize bigint);
CREATE TABLE #OneLog(LogDate datetime, ProcessInfo nvarchar(255), LogText nvarchar(max));
CREATE TABLE #Logs(LogType int,ArchiveNo int,LogDate datetime,ProcessInfo nvarchar(255),LogText nvarchar(max));
CREATE TABLE #Issues(Section nvarchar(128),Detail nvarchar(4000));
DECLARE @Type int=1,@Archive int;
WHILE @Type<=2
BEGIN
 TRUNCATE TABLE #Archives;
 BEGIN TRY
 INSERT #Archives EXEC master.dbo.sp_enumerrorlogs @Type;
 SELECT 'N09 - archive inventory' AS Section,@Type AS LogType,* FROM #Archives ORDER BY ArchiveNo;
 WHILE EXISTS(SELECT 1 FROM #Archives)
 BEGIN
 SELECT @Archive=MIN(ArchiveNo) FROM #Archives;
 TRUNCATE TABLE #OneLog;
 BEGIN TRY
 INSERT #OneLog EXEC master.dbo.xp_readerrorlog @Archive,@Type,NULL,NULL,@Start,@End,N'asc';
 INSERT #Logs SELECT @Type,@Archive,LogDate,ProcessInfo,LogText FROM #OneLog;
 END TRY BEGIN CATCH
 INSERT #Issues VALUES(CONCAT('ERRORLOG ',@Type,'/',@Archive),ERROR_MESSAGE());
 END CATCH;
 DELETE #Archives WHERE ArchiveNo=@Archive;
 END;
 END TRY BEGIN CATCH INSERT #Issues VALUES(CONCAT('Archive enumeration ',@Type),ERROR_MESSAGE()); END CATCH;
 SET @Type+=1;
END;
SELECT 'N09 - HISTORICAL full logs' AS Section,* FROM #Logs ORDER BY LogDate,LogType,ArchiveNo;
SELECT 'N09 - HISTORICAL connectivity candidates' AS Section,* FROM #Logs WHERE LogText LIKE '%10061%' OR LogText LIKE '%258%' OR LogText LIKE '%pre-login%' OR LogText LIKE '%listen%' OR LogText LIKE '%TCP%' OR LogText LIKE '%SNI%' OR LogText LIKE '%IOCP%' OR LogText LIKE '%timeout%' OR LogText LIKE '%178%' ORDER BY LogDate;
PRINT 'N10 - Ring buffer retention and historical connectivity records';
SELECT r.ring_buffer_type, DATEADD(SECOND,CONVERT(int,(r.[timestamp]-i.ms_ticks)/1000),SYSDATETIME()) AS ApproxLocalTime, TRY_CONVERT(xml,r.record) AS RecordXml
INTO #Ring FROM sys.dm_os_ring_buffers r CROSS JOIN sys.dm_os_sys_info i
WHERE r.ring_buffer_type IN ('RING_BUFFER_CONNECTIVITY','RING_BUFFER_SECURITY_ERROR','RING_BUFFER_EXCEPTION','RING_BUFFER_SCHEDULER','RING_BUFFER_SCHEDULER_MONITOR');
SELECT 'N10 - retention' AS Section,ring_buffer_type,COUNT(*) AS Records,MIN(ApproxLocalTime) AS Oldest,MAX(ApproxLocalTime) AS Newest FROM #Ring GROUP BY ring_buffer_type;
SELECT 'N10 - HISTORICAL approximate time' AS Section,* FROM #Ring WHERE ApproxLocalTime>=@Start AND ApproxLocalTime<@End ORDER BY ApproxLocalTime;
SELECT 'N11 - CURRENT XE targets' AS Section,s.name,t.target_name,TRY_CONVERT(xml,t.target_data) AS TargetData FROM sys.dm_xe_sessions s JOIN sys.dm_xe_session_targets t ON s.address=t.event_session_address WHERE s.name='system_health' AND t.target_name='event_file';
IF @ReadXel=1
BEGIN TRY
 DECLARE @File nvarchar(4000),@Pattern nvarchar(4000);
 SELECT @File=TRY_CONVERT(xml,t.target_data).value('(/EventFileTarget/File/@name)[1]','nvarchar(4000)') FROM sys.dm_xe_sessions s JOIN sys.dm_xe_session_targets t ON s.address=t.event_session_address WHERE s.name='system_health' AND t.target_name='event_file';
 IF @File IS NULL THROW 50001,'system_health file target not found',1;
 SET @Pattern=LEFT(@File,LEN(@File)-CHARINDEX(N'\',REVERSE(@File))+1)+N'system_health*.xel';
 SELECT 'N11 - HISTORICAL XE' AS Section,timestamp_utc,object_name,TRY_CONVERT(xml,event_data) AS EventData,file_name FROM sys.fn_xe_file_target_read_file(@Pattern,NULL,NULL,NULL) WHERE timestamp_utc>=@StartUtc AND timestamp_utc<@EndUtc ORDER BY timestamp_utc;
END TRY BEGIN CATCH INSERT #Issues VALUES('XEL',ERROR_MESSAGE()); END CATCH;
ELSE PRINT 'N11 - XEL scan skipped; set @ReadXel=1 only if approved.';
SELECT 'N12 - collection errors' AS Section,* FROM #Issues;
DROP TABLE #Ring,#Logs,#OneLog,#Archives,#Issues;
SET LOCK_TIMEOUT -1;
