-- Account, region, and that this account has Cortex AI Gateway.
SELECT CURRENT_ORGANIZATION_NAME() || '-' || CURRENT_ACCOUNT_NAME() AS account,
       CURRENT_REGION() AS region,
       CURRENT_USER() AS user_name;

USE ROLE ACCOUNTADMIN;
SHOW AI GATEWAYS;
