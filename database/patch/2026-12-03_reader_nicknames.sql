-- Existing installations: run as database owner after 003_reviews_announcements.sql.
-- Only fixture nicknames are migrated: 12 non-login fixtures plus the original two mapped sample readers.
-- Preserve independently chosen display names. Book reviews keep their content and timestamps.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL lockwait_timeout = 5000;
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='catalog'
   AND table_name='review' AND column_name='author_display_name') THEN
  ALTER TABLE catalog.review ADD COLUMN author_display_name varchar(100);
 END IF;
END $$;

-- Collect and freeze only verified author IDs. Never match ordinary accounts by a name alone.
LOCK TABLE iam.app_user IN SHARE ROW EXCLUSIVE MODE;
-- Borrower-facing names are a narrow projection; loan readers need no access to iam.
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='loan'
  AND table_name='borrower_account' AND column_name='public_display_name') THEN
  ALTER TABLE loan.borrower_account ADD COLUMN public_display_name varchar(100);
 END IF;
END $$;
CREATE TEMP TABLE IF NOT EXISTS bit_nickname_targets (
 user_id bigint PRIMARY KEY, previous_name varchar(100), new_name varchar(100),
 synthetic boolean NOT NULL, old_card_name varchar(100), former_nick varchar(100), login_name varchar(64)
) ON COMMIT DELETE ROWS;
TRUNCATE TABLE pg_temp.bit_nickname_targets;
INSERT INTO pg_temp.bit_nickname_targets
 SELECT u.user_id,u.display_name,v.new_name,true,'课程演示读者 '||lpad(v.n::text,2,'0'),v.old_nick,u.username
 FROM (VALUES (1,'纸间松风','陈思远','阿栗'),
           (2,'晚归的鸽子','周宁','半糖乌龙'),
           (3,'阿栗','李嘉欣','小卷毛'),
           (4,'半盏清茶','顾文清','书签掉了'),
           (5,'慢慢翻页','程昕','木木'),
           (6,'小满','赵雨桐','今天读几页'),
           (7,'北窗听雨','许知行','北窗'),
           (8,'蓝墨水','梁悦','蓝墨水'),
           (9,'山雀','韩若琳','山雀'),
           (10,'白舟','宋明轩','阿舟'),
           (11,'橘子汽水','唐婧','橘子汽水'),
           (12,'青禾','沈一帆','小满')) AS v(n,old_nick,old_name,new_name)
 JOIN iam.app_user u ON u.username='bit_demo26_r'||lpad(v.n::text,2,'0')
 WHERE NOT u.enabled AND NOT u.deleted AND u.password_hash='!BIT-DEMO-202612-SYNTHETIC!'
 AND btrim(u.display_name) IN(v.old_nick,v.old_name,v.new_name,'课程演示读者 '||lpad(v.n::text,2,'0'),u.username,'');

INSERT INTO pg_temp.bit_nickname_targets
 SELECT u.user_id,u.display_name,s.new_name,false,s.old_name,s.former_name,u.username
 FROM (VALUES (1,'reader01','读者一','林嘉禾','白桃乌龙'),(2,'reader02','读者二','吴书言','慢慢读')) AS s(id,uname,old_name,former_name,new_name)
 JOIN iam.app_user u ON u.user_id=s.id AND u.username=s.uname AND NOT u.deleted
 WHERE btrim(u.display_name) IN(s.old_name,s.former_name,s.new_name,s.uname,'')
 AND EXISTS (SELECT 1 FROM iam.user_role ur JOIN iam.app_role ro ON ro.role_id=ur.role_id
             WHERE ur.user_id=u.user_id AND ro.role_code='READER')
 AND EXISTS (SELECT 1 FROM iam.db_identity_mapping m WHERE m.user_id=u.user_id
             AND m.service_code='catalog' AND m.db_username='db_catalog_'||s.uname)
 AND EXISTS (SELECT 1 FROM iam.db_identity_mapping m WHERE m.user_id=u.user_id
             AND m.service_code='loan' AND m.db_username='db_loan_'||s.uname);

UPDATE iam.app_user u SET display_name=t.new_name,updated_at=localtimestamp
 FROM pg_temp.bit_nickname_targets t WHERE u.user_id=t.user_id AND u.display_name IS DISTINCT FROM t.new_name;
UPDATE report.reader_dim d SET display_name=t.new_name,source_updated_at=u.updated_at,synced_at=localtimestamp
 FROM pg_temp.bit_nickname_targets t JOIN iam.app_user u ON u.user_id=t.user_id
 WHERE d.user_id=t.user_id AND NOT d.deleted AND d.role_code='READER' AND d.display_name IS DISTINCT FROM t.new_name
 AND (t.synthetic OR nullif(btrim(d.display_name),'') IS NULL OR btrim(d.display_name) IN(t.old_card_name,t.former_nick,t.previous_name,t.login_name));
UPDATE loan.borrower_account a SET public_display_name=t.new_name FROM pg_temp.bit_nickname_targets t
 WHERE t.user_id=a.user_id AND a.public_display_name IS DISTINCT FROM t.new_name
 AND (t.synthetic OR nullif(btrim(a.public_display_name),'') IS NULL OR
 btrim(a.public_display_name) IN(t.old_card_name,t.former_nick,t.previous_name,t.login_name));
-- Snapshot chosen display names only. Rows without a publishable name retain NULL.
-- An IAM login name may itself have been used by older data as a placeholder.
UPDATE loan.borrower_account a SET public_display_name=btrim(u.display_name)
 FROM iam.app_user u WHERE u.user_id=a.user_id AND NOT u.deleted
 AND nullif(btrim(u.display_name),'') IS NOT NULL AND lower(btrim(u.display_name))<>lower(btrim(u.username))
 AND (nullif(btrim(a.public_display_name),'') IS NULL OR lower(btrim(a.public_display_name))=lower(btrim(u.username)))
 AND a.public_display_name IS DISTINCT FROM btrim(u.display_name);
-- All archived and public reviews of non-login fixture authors; for the two login-capable
-- seed readers, replace only a missing or specifically known placeholder signature.
UPDATE catalog.review r SET author_display_name=t.new_name
 FROM pg_temp.bit_nickname_targets t WHERE r.user_id=t.user_id AND r.author_display_name IS DISTINCT FROM t.new_name
 AND (t.synthetic OR nullif(btrim(r.author_display_name),'') IS NULL OR
      btrim(r.author_display_name) IN(t.old_card_name,t.former_nick,t.previous_name,t.login_name));
SELECT count(*) AS matched_readers, sum(CASE WHEN synthetic THEN 1 ELSE 0 END) AS matched_synthetic
 FROM pg_temp.bit_nickname_targets;
COMMIT;
