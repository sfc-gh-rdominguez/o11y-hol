-- Who the app is signed in as, and whether that identity may resolve cases.
-- The UI hides the actions without the resolver role; RESOLVE_CASE enforces it.
-- Binds: none
SELECT CURRENT_USER() AS USER_NAME, CURRENT_ROLE() AS ROLE_NAME,
       IS_ROLE_IN_SESSION('TRACE_LAB_APP_RESOLVER_RL') AS CAN_RESOLVE
