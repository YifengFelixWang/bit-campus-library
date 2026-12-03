-- Run after 003_reviews_announcements.sql, as the database owner with cross-schema access.
-- No runtime role receives IAM or report permissions. Existing snapshots survive subsequent runs.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL lockwait_timeout = 5000;
-- openGauss installations used by the course also support this catalog check.
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='catalog'
   AND table_name='review' AND column_name='author_display_name') THEN
  ALTER TABLE catalog.review ADD COLUMN author_display_name varchar(100);
 END IF;
END $$;
CREATE TEMP TABLE IF NOT EXISTS bit_review_fixture_names(n integer PRIMARY KEY, uname varchar(64), nickname varchar(100)) ON COMMIT DELETE ROWS;
TRUNCATE TABLE pg_temp.bit_review_fixture_names;
INSERT INTO pg_temp.bit_review_fixture_names(n,uname,nickname)
 SELECT v.n,'bit_demo26_r'||lpad(v.n::text,2,'0'),v.nickname FROM (VALUES (1,'阿栗'),(2,'半糖乌龙'),(3,'小卷毛'),(4,'书签掉了'),(5,'木木'),(6,'今天读几页'),(7,'北窗'),(8,'蓝墨水'),(9,'山雀'),(10,'阿舟'),(11,'橘子汽水'),(12,'小满')) AS v(n,nickname);
UPDATE iam.app_user u SET display_name=p.nickname,updated_at=localtimestamp
 FROM pg_temp.bit_review_fixture_names p WHERE u.username=p.uname AND u.password_hash='!BIT-DEMO-202612-SYNTHETIC!'
 AND NOT u.enabled AND NOT u.deleted AND btrim(u.display_name) IN(p.nickname,p.uname,'','课程演示读者 '||lpad(p.n::text,2,'0'),
   CASE p.n WHEN 1 THEN '纸间松风' WHEN 2 THEN '晚归的鸽子' WHEN 3 THEN '阿栗' WHEN 4 THEN '半盏清茶' WHEN 5 THEN '慢慢翻页' WHEN 6 THEN '小满' WHEN 7 THEN '北窗听雨' WHEN 8 THEN '蓝墨水' WHEN 9 THEN '山雀' WHEN 10 THEN '白舟' WHEN 11 THEN '橘子汽水' WHEN 12 THEN '青禾' END,
   CASE p.n WHEN 1 THEN '陈思远' WHEN 2 THEN '周宁' WHEN 3 THEN '李嘉欣' WHEN 4 THEN '顾文清' WHEN 5 THEN '程昕' WHEN 6 THEN '赵雨桐' WHEN 7 THEN '许知行' WHEN 8 THEN '梁悦' WHEN 9 THEN '韩若琳' WHEN 10 THEN '宋明轩' WHEN 11 THEN '唐婧' WHEN 12 THEN '沈一帆' END)
 AND u.display_name IS DISTINCT FROM p.nickname;
UPDATE report.reader_dim d SET display_name=p.nickname,source_updated_at=u.updated_at,synced_at=localtimestamp
 FROM iam.app_user u JOIN pg_temp.bit_review_fixture_names p ON u.username=p.uname AND u.password_hash='!BIT-DEMO-202612-SYNTHETIC!'
 AND NOT u.enabled AND NOT u.deleted
 WHERE d.user_id=u.user_id AND u.display_name=p.nickname AND d.display_name IS DISTINCT FROM p.nickname;
-- Match the seed's book ISBN, reader assignment, copy barcode, both audited request keys,
-- and original review timestamp. Other reviews by the same author are outside this update.
WITH finished AS (
 SELECT p.nickname,u.user_id,b.book_id,l.returned_at
 FROM pg_temp.bit_review_fixture_names p
 JOIN iam.app_user u ON u.username=p.uname AND u.password_hash='!BIT-DEMO-202612-SYNTHETIC!'
 AND NOT u.enabled AND NOT u.deleted
 CROSS JOIN (VALUES (1,'9787115447630'),(2,'9787115351531'),(3,'9787115318978'),(4,'9787111785095'),(5,'9787108018809'),(6,'9787506365680'),(7,'9787020042494'),(8,'9787569076134')) AS ed(pos,isbn)
 JOIN catalog.book b ON b.isbn=ed.isbn
 CROSS JOIN generate_series(1,4) AS slots(slot)
 JOIN loan.book_copy c ON c.book_id=b.book_id AND c.barcode='DEMO26-'||b.isbn||'-'||lpad(slots.slot::text,2,'0')
 JOIN loan.loan_record l ON l.user_id=u.user_id AND l.book_id=b.book_id AND l.copy_id=c.copy_id AND l.status='RETURNED'
 JOIN loan.request_dedup bo ON bo.loan_id=l.loan_id AND bo.copy_id=c.copy_id AND bo.user_id=3 AND bo.operation_type='BORROW'
    AND bo.request_no='BITDEMO26-B-'||b.isbn||'-'||slots.slot
 JOIN loan.request_dedup ret ON ret.loan_id=l.loan_id AND ret.copy_id=c.copy_id AND ret.user_id=3 AND ret.operation_type='RETURN'
    AND ret.request_no='BITDEMO26-R-'||b.isbn||'-'||slots.slot
 WHERE u.display_name=p.nickname AND slots.slot<=2+(ed.pos%3) AND p.n=1+((ed.pos*2+slots.slot-1)%12)
)
UPDATE catalog.review r SET author_display_name=f.nickname,
 content=CASE WHEN r.content LIKE '【课程演示】%' THEN substr(r.content,char_length('【课程演示】')+1) ELSE r.content END
FROM finished f WHERE r.book_id=f.book_id AND r.user_id=f.user_id AND r.created_at=f.returned_at+interval '3 hours'
 AND (r.author_display_name IS DISTINCT FROM f.nickname OR r.content LIKE '【课程演示】%');

-- Use a chosen public display name only. The registration form defaults an empty name to the login.
UPDATE catalog.review r SET author_display_name=btrim(u.display_name)
 FROM iam.app_user u WHERE u.user_id=r.user_id AND NOT u.deleted
 AND nullif(btrim(r.author_display_name),'') IS NULL
 AND nullif(btrim(u.display_name),'') IS NOT NULL AND lower(btrim(u.display_name))<>lower(btrim(u.username));
COMMIT;
