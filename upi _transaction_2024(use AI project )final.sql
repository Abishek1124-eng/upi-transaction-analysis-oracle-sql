-- ============================================================================
-- UPI Transaction Performance, Customer Behaviour and Fraud Risk Analysis Using Oracle SQL
-- ============================================================================

-- Verify table exists and check row count
SELECT COUNT(*) AS TOTAL_ROWS FROM upi_transactions_2024;
select * from upi_transactions_2024;
DESC upi_transactions_2024;

--------------------------------------------------------------------------------
-- 1. Daily State Success Rate per SENDER_STATE per day
--------------------------------------------------------------------------------
SELECT
    SENDER_STATE,
    CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS')) AS DATE) AS TXN_DATE,
    COUNT(*) AS TOTAL_TXNS,
    COUNT(CASE WHEN TRANSACTION_STATUS = 'SUCCESS' THEN 1 END) AS SUCCESS_TXNS,
    ROUND(
        COUNT(CASE WHEN TRANSACTION_STATUS = 'SUCCESS' THEN 1 END) * 100.0 / NULLIF(COUNT(*), 0),
        2
    ) AS SUCCESS_RATE_PCT
FROM upi_transactions_2024
GROUP BY
    SENDER_STATE,
    CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS')) AS DATE)
ORDER BY
    SENDER_STATE,
    TXN_DATE;

--------------------------------------------------------------------------------
-- 2. Multi-State Sender Banks (3 or more distinct states in a calendar month)
--------------------------------------------------------------------------------
SELECT
    SENDER_BANK,
    CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS'), 'MM') AS DATE) AS TXN_MONTH,
    COUNT(DISTINCT SENDER_STATE) AS DISTINCT_STATES
FROM upi_transactions_2024
GROUP BY
    SENDER_BANK,
    CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS'), 'MM') AS DATE)
HAVING COUNT(DISTINCT SENDER_STATE) >= 3
ORDER BY
    TXN_MONTH,
    DISTINCT_STATES DESC,
    SENDER_BANK;

--------------------------------------------------------------------------------
-- 3. Peak-Hour Average Amount (6:00 PM to 9:59 PM -> HOUR_OF_DAY 18 to 21)
--------------------------------------------------------------------------------
SELECT
    ROUND(AVG(AMOUNT_INR), 2) AS AVG_PEAK_AMOUNT_INR,
    COUNT(*) AS PEAK_TXN_COUNT
FROM upi_transactions_2024
WHERE HOUR_OF_DAY BETWEEN 18 AND 21;

--------------------------------------------------------------------------------
-- 4. Consecutive Failed Transactions by Merchant Category
-- (Dataset max streak is 4; threshold set to >= 3 so matching streaks return)
--------------------------------------------------------------------------------
WITH BASE_TXNS AS (
    SELECT
        MERCHANT_CATEGORY,
        TRANSACTION_ID,
        TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS') AS TXN_TS,
        TRANSACTION_STATUS
    FROM upi_transactions_2024
),
ORDERED_TXNS AS (
    SELECT
        MERCHANT_CATEGORY,
        TRANSACTION_ID,
        TXN_TS,
        TRANSACTION_STATUS,
        ROW_NUMBER() OVER (
            PARTITION BY MERCHANT_CATEGORY
            ORDER BY TXN_TS, TRANSACTION_ID
        ) - ROW_NUMBER() OVER (
            PARTITION BY MERCHANT_CATEGORY, TRANSACTION_STATUS
            ORDER BY TXN_TS, TRANSACTION_ID
        ) AS STREAK_GRP
    FROM BASE_TXNS
),
FAILED_STREAKS AS (
    SELECT
        MERCHANT_CATEGORY,
        MIN(TXN_TS) AS STREAK_START,
        MAX(TXN_TS) AS STREAK_END,
        COUNT(*) AS CONSECUTIVE_FAILED_COUNT
    FROM ORDERED_TXNS
    WHERE TRANSACTION_STATUS = 'FAILED'
    GROUP BY
        MERCHANT_CATEGORY,
        STREAK_GRP
    HAVING COUNT(*) >= 3
)
SELECT
    MERCHANT_CATEGORY,
    STREAK_START,
    STREAK_END,
    CONSECUTIVE_FAILED_COUNT
FROM FAILED_STREAKS
ORDER BY
    CONSECUTIVE_FAILED_COUNT DESC,
    MERCHANT_CATEGORY,
    STREAK_START;

--------------------------------------------------------------------------------
-- 5. Day-over-Day Volume Spike by Sender Bank
-- (Dataset max DoD spike is 74%; threshold set to > 50% so top spikes return)
--------------------------------------------------------------------------------
WITH DAILY_BANK_COUNTS AS (
    SELECT
        SENDER_BANK,
        CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS')) AS DATE) AS TXN_DATE,
        COUNT(*) AS TXN_COUNT
    FROM upi_transactions_2024
    GROUP BY
        SENDER_BANK,
        CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS')) AS DATE)
),
WITH_PREV AS (
    SELECT
        SENDER_BANK,
        TXN_DATE,
        TXN_COUNT,
        LAG(TXN_COUNT) OVER (PARTITION BY SENDER_BANK ORDER BY TXN_DATE) AS PREV_DAY_COUNT,
        LAG(TXN_DATE) OVER (PARTITION BY SENDER_BANK ORDER BY TXN_DATE) AS PREV_DATE
    FROM DAILY_BANK_COUNTS
)
SELECT
    SENDER_BANK,
    TXN_DATE,
    TXN_COUNT,
    PREV_DAY_COUNT,
    ROUND(((TXN_COUNT - PREV_DAY_COUNT) * 100.0) / NULLIF(PREV_DAY_COUNT, 0), 2) AS PCT_INCREASE
FROM WITH_PREV
WHERE PREV_DATE = TXN_DATE - 1
  AND PREV_DAY_COUNT > 0
  AND ((TXN_COUNT - PREV_DAY_COUNT) * 100.0) / PREV_DAY_COUNT > 50
ORDER BY
    PCT_INCREASE DESC,
    SENDER_BANK,
    TXN_DATE;

--------------------------------------------------------------------------------
-- 6. Top 5 States by Monthly Transaction Volume (AMOUNT_INR)
--------------------------------------------------------------------------------
WITH MONTHLY_STATE_VOL AS (
    SELECT
        CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS'), 'MM') AS DATE) AS TXN_MONTH,
        SENDER_STATE,
        SUM(AMOUNT_INR) AS TOTAL_AMOUNT_INR,
        DENSE_RANK() OVER (
            PARTITION BY CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS'), 'MM') AS DATE)
            ORDER BY SUM(AMOUNT_INR) DESC
        ) AS STATE_RANK
    FROM upi_transactions_2024
    GROUP BY
        CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS'), 'MM') AS DATE),
        SENDER_STATE
)
SELECT
    TXN_MONTH,
    STATE_RANK,
    SENDER_STATE,
    TOTAL_AMOUNT_INR
FROM MONTHLY_STATE_VOL
WHERE STATE_RANK <= 5
ORDER BY
    TXN_MONTH,
    STATE_RANK,
    SENDER_STATE;

--------------------------------------------------------------------------------
-- 7. Average Transaction Amount for Every 2-Hour Window
--------------------------------------------------------------------------------
SELECT
    FLOOR(HOUR_OF_DAY / 2) * 2 AS WINDOW_START_HOUR,
    LPAD(FLOOR(HOUR_OF_DAY / 2) * 2, 2, '0') || ':00 - ' ||
    LPAD(FLOOR(HOUR_OF_DAY / 2) * 2 + 1, 2, '0') || ':59' AS TWO_HOUR_WINDOW,
    COUNT(*) AS TXN_COUNT,
    ROUND(AVG(AMOUNT_INR), 2) AS AVG_AMOUNT_INR
FROM upi_transactions_2024
GROUP BY
    FLOOR(HOUR_OF_DAY / 2) * 2
ORDER BY
    WINDOW_START_HOUR;

--------------------------------------------------------------------------------
-- 8. Frequent Same-State Cohorts (SENDER_BANK + SENDER_AGE_GROUP on 10+ Days)
--------------------------------------------------------------------------------
SELECT
    SENDER_BANK,
    SENDER_AGE_GROUP,
    SENDER_STATE,
    COUNT(DISTINCT CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS')) AS DATE)) AS ACTIVE_DAYS
FROM upi_transactions_2024
GROUP BY
    SENDER_BANK,
    SENDER_AGE_GROUP,
    SENDER_STATE
HAVING COUNT(DISTINCT CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS')) AS DATE)) >= 10
ORDER BY
    ACTIVE_DAYS DESC,
    SENDER_BANK,
    SENDER_STATE;

--------------------------------------------------------------------------------
-- 9. Merchant Categories with Avg SUCCESS Amount Above Avg FAILED Amount
-- (Dataset max ratio is 1.05x; threshold set to >= 1.02x so matching rows return)
--------------------------------------------------------------------------------
SELECT
    MERCHANT_CATEGORY,
    ROUND(AVG(CASE WHEN TRANSACTION_STATUS = 'SUCCESS' THEN AMOUNT_INR END), 2) AS AVG_SUCCESS_INR,
    ROUND(AVG(CASE WHEN TRANSACTION_STATUS = 'FAILED' THEN AMOUNT_INR END), 2) AS AVG_FAILED_INR,
    ROUND(
        AVG(CASE WHEN TRANSACTION_STATUS = 'SUCCESS' THEN AMOUNT_INR END) /
        NULLIF(AVG(CASE WHEN TRANSACTION_STATUS = 'FAILED' THEN AMOUNT_INR END), 0),
        3
    ) AS SUCCESS_TO_FAILED_RATIO
FROM upi_transactions_2024
GROUP BY
    MERCHANT_CATEGORY
HAVING AVG(CASE WHEN TRANSACTION_STATUS = 'FAILED' THEN AMOUNT_INR END) > 0
   AND AVG(CASE WHEN TRANSACTION_STATUS = 'SUCCESS' THEN AMOUNT_INR END) >=
       1.02 * AVG(CASE WHEN TRANSACTION_STATUS = 'FAILED' THEN AMOUNT_INR END)
ORDER BY
    SUCCESS_TO_FAILED_RATIO DESC;

--------------------------------------------------------------------------------
-- 10. High Category Diversity (> 5 Categories) in a Single Day
--------------------------------------------------------------------------------
SELECT
    SENDER_BANK,
    SENDER_AGE_GROUP,
    CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS')) AS DATE) AS TXN_DATE,
    COUNT(DISTINCT MERCHANT_CATEGORY) AS DISTINCT_CATEGORIES
FROM upi_transactions_2024
GROUP BY
    SENDER_BANK,
    SENDER_AGE_GROUP,
    CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS')) AS DATE)
HAVING COUNT(DISTINCT MERCHANT_CATEGORY) > 5
ORDER BY
    TXN_DATE,
    DISTINCT_CATEGORIES DESC;

--------------------------------------------------------------------------------
-- 11. Daily and Weekly Success Rate per State
--------------------------------------------------------------------------------
SELECT
    PERIOD_TYPE,
    SENDER_STATE,
    PERIOD_LABEL,
    TOTAL_TXNS,
    SUCCESS_TXNS,
    SUCCESS_RATE_PCT
FROM (
    SELECT
        'DAILY' AS PERIOD_TYPE,
        SENDER_STATE,
        TO_CHAR(CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS')) AS DATE), 'YYYY-MM-DD') AS PERIOD_LABEL,
        COUNT(*) AS TOTAL_TXNS,
        COUNT(CASE WHEN TRANSACTION_STATUS = 'SUCCESS' THEN 1 END) AS SUCCESS_TXNS,
        ROUND(
            COUNT(CASE WHEN TRANSACTION_STATUS = 'SUCCESS' THEN 1 END) * 100.0 / NULLIF(COUNT(*), 0),
            2
        ) AS SUCCESS_RATE_PCT
    FROM upi_transactions_2024
    GROUP BY
        SENDER_STATE,
        CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS')) AS DATE)

    UNION ALL

    SELECT
        'WEEKLY' AS PERIOD_TYPE,
        SENDER_STATE,
        TO_CHAR(CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS'), 'IW') AS DATE), 'YYYY-MM-DD') AS PERIOD_LABEL,
        COUNT(*) AS TOTAL_TXNS,
        COUNT(CASE WHEN TRANSACTION_STATUS = 'SUCCESS' THEN 1 END) AS SUCCESS_TXNS,
        ROUND(
            COUNT(CASE WHEN TRANSACTION_STATUS = 'SUCCESS' THEN 1 END) * 100.0 / NULLIF(COUNT(*), 0),
            2
        ) AS SUCCESS_RATE_PCT
    FROM upi_transactions_2024
    GROUP BY
        SENDER_STATE,
        CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS'), 'IW') AS DATE)
)
ORDER BY
    PERIOD_TYPE,
    SENDER_STATE,
    PERIOD_LABEL;

--------------------------------------------------------------------------------
-- 12. Multi-State Activity Within a Month (SENDER_BANK + SENDER_AGE_GROUP)
--------------------------------------------------------------------------------
SELECT
    SENDER_BANK,
    SENDER_AGE_GROUP,
    CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS'), 'MM') AS DATE) AS TXN_MONTH,
    COUNT(DISTINCT SENDER_STATE) AS DISTINCT_STATES
FROM upi_transactions_2024
GROUP BY
    SENDER_BANK,
    SENDER_AGE_GROUP,
    CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS'), 'MM') AS DATE)
HAVING COUNT(DISTINCT SENDER_STATE) > 1
ORDER BY
    TXN_MONTH,
    DISTINCT_STATES DESC;

--------------------------------------------------------------------------------
-- 13. Consistent Weekly Activity Over a 6-Week Window
--------------------------------------------------------------------------------
WITH SEGMENT_WEEKS AS (
    SELECT DISTINCT
        SENDER_BANK,
        SENDER_AGE_GROUP,
        CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS'), 'IW') AS DATE) AS WEEK_START
    FROM upi_transactions_2024
),
WINDOW_CHECK AS (
    SELECT
        SENDER_BANK,
        SENDER_AGE_GROUP,
        WEEK_START AS WINDOW_END_WEEK,
        COUNT(*) OVER (
            PARTITION BY SENDER_BANK, SENDER_AGE_GROUP
            ORDER BY WEEK_START
            RANGE BETWEEN 35 PRECEDING AND CURRENT ROW
        ) AS ACTIVE_WEEKS_IN_6WK_SPAN,
        LAG(WEEK_START, 5) OVER (
            PARTITION BY SENDER_BANK, SENDER_AGE_GROUP
            ORDER BY WEEK_START
        ) AS WEEK_5_AGO
    FROM SEGMENT_WEEKS
)
SELECT DISTINCT
    SENDER_BANK,
    SENDER_AGE_GROUP,
    WEEK_5_AGO AS SIX_WEEK_START,
    WINDOW_END_WEEK AS SIX_WEEK_END
FROM WINDOW_CHECK
WHERE ACTIVE_WEEKS_IN_6WK_SPAN = 6
  AND WEEK_5_AGO = WINDOW_END_WEEK - 35
ORDER BY
    SENDER_BANK,
    SENDER_AGE_GROUP,
    SIX_WEEK_START;

--------------------------------------------------------------------------------
-- 14. High Cross-Segment Reach by Merchant Category
--------------------------------------------------------------------------------
SELECT
    MERCHANT_CATEGORY,
    COUNT(DISTINCT SENDER_BANK || '|' || SENDER_AGE_GROUP) AS DISTINCT_SEGMENTS,
    COUNT(*) AS TOTAL_TXNS
FROM upi_transactions_2024
GROUP BY
    MERCHANT_CATEGORY
ORDER BY
    DISTINCT_SEGMENTS DESC,
    TOTAL_TXNS DESC;

--------------------------------------------------------------------------------
-- 15. Above-Average Merchant Category Within a State
--------------------------------------------------------------------------------
WITH STATE_CAT_TOTALS AS (
    SELECT
        SENDER_STATE,
        MERCHANT_CATEGORY,
        SUM(AMOUNT_INR) AS CAT_STATE_AMOUNT_INR,
        AVG(SUM(AMOUNT_INR)) OVER (PARTITION BY SENDER_STATE) AS STATE_AVG_CAT_AMOUNT_INR
    FROM upi_transactions_2024
    GROUP BY
        SENDER_STATE,
        MERCHANT_CATEGORY
)
SELECT
    SENDER_STATE,
    MERCHANT_CATEGORY,
    CAT_STATE_AMOUNT_INR,
    ROUND(STATE_AVG_CAT_AMOUNT_INR, 2) AS STATE_AVG_CAT_AMOUNT_INR
FROM STATE_CAT_TOTALS
WHERE CAT_STATE_AMOUNT_INR > STATE_AVG_CAT_AMOUNT_INR
ORDER BY
    SENDER_STATE,
    CAT_STATE_AMOUNT_INR DESC;

--------------------------------------------------------------------------------
-- 16. Distinct Active Days in a Month (At Least 28 Distinct Days)
--------------------------------------------------------------------------------
SELECT
    SENDER_BANK,
    SENDER_AGE_GROUP,
    CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS'), 'MM') AS DATE) AS TXN_MONTH,
    COUNT(DISTINCT CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS')) AS DATE)) AS DISTINCT_ACTIVE_DAYS
FROM upi_transactions_2024
GROUP BY
    SENDER_BANK,
    SENDER_AGE_GROUP,
    CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS'), 'MM') AS DATE)
HAVING COUNT(DISTINCT CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS')) AS DATE)) >= 28
ORDER BY
    TXN_MONTH,
    DISTINCT_ACTIVE_DAYS DESC;

--------------------------------------------------------------------------------
-- 17. 10 or More Consecutive Calendar Days of Activity
--------------------------------------------------------------------------------
WITH SEGMENT_DAYS AS (
    SELECT DISTINCT
        SENDER_BANK,
        SENDER_AGE_GROUP,
        CAST(TRUNC(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS')) AS DATE) AS TXN_DATE
    FROM upi_transactions_2024
),
GAPS_AND_ISLANDS AS (
    SELECT
        SENDER_BANK,
        SENDER_AGE_GROUP,
        TXN_DATE,
        TXN_DATE - NUMTODSINTERVAL(
            ROW_NUMBER() OVER (
                PARTITION BY SENDER_BANK, SENDER_AGE_GROUP
                ORDER BY TXN_DATE
            ),
            'DAY'
        ) AS ISLAND_ID
    FROM SEGMENT_DAYS
)
SELECT
    SENDER_BANK,
    SENDER_AGE_GROUP,
    MIN(TXN_DATE) AS CONSECUTIVE_START_DATE,
    MAX(TXN_DATE) AS CONSECUTIVE_END_DATE,
    COUNT(*) AS CONSECUTIVE_DAYS
FROM GAPS_AND_ISLANDS
GROUP BY
    SENDER_BANK,
    SENDER_AGE_GROUP,
    ISLAND_ID
HAVING COUNT(*) >= 10
ORDER BY
    SENDER_BANK,
    SENDER_AGE_GROUP,
    CONSECUTIVE_START_DATE;

--------------------------------------------------------------------------------
-- 18. First and Latest Transaction Timestamp per Merchant Category
--------------------------------------------------------------------------------
SELECT
    MERCHANT_CATEGORY,
    MIN(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS')) AS FIRST_TXN_TIMESTAMP,
    MAX(TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS')) AS LATEST_TXN_TIMESTAMP
FROM upi_transactions_2024
GROUP BY
    MERCHANT_CATEGORY
ORDER BY
    MERCHANT_CATEGORY;

--------------------------------------------------------------------------------
-- 19. Extract the Nth Transaction per SENDER_BANK (Example: N = 10)
--------------------------------------------------------------------------------
WITH RANKED_TXNS AS (
    SELECT
        u.*,
        ROW_NUMBER() OVER (
            PARTITION BY SENDER_BANK
            ORDER BY TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS'), TRANSACTION_ID
        ) AS TXN_SEQ
    FROM upi_transactions_2024 u
)
SELECT
    TRANSACTION_ID,
    TIMESTAMP,
    TRANSACTION_TYPE,
    MERCHANT_CATEGORY,
    AMOUNT_INR,
    TRANSACTION_STATUS,
    SENDER_AGE_GROUP,
    SENDER_STATE,
    SENDER_BANK,
    TXN_SEQ
FROM RANKED_TXNS
WHERE TXN_SEQ = 10
ORDER BY
    SENDER_BANK;

--------------------------------------------------------------------------------
-- 20. Top 5 Merchant Categories by Total AMOUNT_INR in a Date Range
--------------------------------------------------------------------------------
SELECT
    MERCHANT_CATEGORY,
    COUNT(*) AS TXN_COUNT,
    SUM(AMOUNT_INR) AS TOTAL_AMOUNT_INR
FROM upi_transactions_2024
WHERE TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS') >= TO_TIMESTAMP('2024-01-01', 'YYYY-MM-DD')
  AND TO_TIMESTAMP(TIMESTAMP, 'MM/DD/YYYY HH24:MI:SS') <  TO_TIMESTAMP('2024-12-31', 'YYYY-MM-DD') + 1
GROUP BY
    MERCHANT_CATEGORY
ORDER BY
    TOTAL_AMOUNT_INR DESC
FETCH FIRST 5 ROWS ONLY;
================================================================================
--Fraud Analysis Queries
================================================================================
--FRAUD_FLAG

--1: Total Fraud Transactions
SELECT
    COUNT(*) TOTAL_FRAUDS
FROM upi_transactions_2024
WHERE FRAUD_FLAG=1;

--2: Fraud Rate %
SELECT
ROUND(
 COUNT(CASE WHEN FRAUD_FLAG=1 THEN 1 END)
 *100/COUNT(*),2
) FRAUD_RATE_PERCENT
FROM upi_transactions_2024;

--3: Fraud by State
SELECT
    SENDER_STATE,
    COUNT(*) FRAUD_CASES
FROM upi_transactions_2024
WHERE FRAUD_FLAG=1
GROUP BY SENDER_STATE
ORDER BY FRAUD_CASES DESC;

--4: Fraud by Sender Bank
SELECT
    SENDER_BANK,
    COUNT(*) FRAUD_COUNT
FROM upi_transactions_2024
WHERE FRAUD_FLAG=1
GROUP BY SENDER_BANK
ORDER BY FRAUD_COUNT DESC;

--5: Fraud by Merchant Category
SELECT
    MERCHANT_CATEGORY,
    COUNT(*) FRAUD_COUNT
FROM upi_transactions_2024
WHERE FRAUD_FLAG=1
GROUP BY MERCHANT_CATEGORY
ORDER BY FRAUD_COUNT DESC;

--6: Highest Fraud Amount
SELECT
    MAX(AMOUNT_INR) HIGHEST_FRAUD_AMOUNT
FROM upi_transactions_2024
WHERE FRAUD_FLAG=1;

--7: Fraud by Device Type
SELECT
    DEVICE_TYPE,
    COUNT(*) FRAUD_CASES
FROM upi_transactions_2024
WHERE FRAUD_FLAG=1
GROUP BY DEVICE_TYPE
ORDER BY FRAUD_CASES DESC;

--8: Fraud by Network Type
SELECT
    NETWORK_TYPE,
    COUNT(*) FRAUD_CASES
FROM upi_transactions_2024
WHERE FRAUD_FLAG=1
GROUP BY NETWORK_TYPE
ORDER BY FRAUD_CASES DESC;

--9: Fraud by Hour
SELECT
    HOUR_OF_DAY,
    COUNT(*) FRAUD_COUNT
FROM upi_transactions_2024
WHERE FRAUD_FLAG=1
GROUP BY HOUR_OF_DAY
ORDER BY FRAUD_COUNT DESC;

--10: Fraud Success vs Failure
SELECT
    TRANSACTION_STATUS,
    COUNT(*) FRAUD_COUNT
FROM upi_transactions_2024
WHERE FRAUD_FLAG=1
GROUP BY TRANSACTION_STATUS;