-- BIT 书屋可选课程演示数据：8 种书、48 册、12 位停用登录的演示读者。
-- 已初始化的 library 库，由初始管理员使用 gsql 在新会话运行。
-- 在运行 gsql 的环境中提供现有 LOAN_DB_LIBRARIAN01_PASSWORD。
-- 先将 web/covers/<ISBN>.jpg 部署到馆藏封面目录。
-- gsql -X -d library -v ON_ERROR_STOP=1 -f database/patch/2026-12-03_demo_reading.sql
\set ON_ERROR_STOP on
\set bit_seed_librarian_pw `printenv LOAN_DB_LIBRARIAN01_PASSWORD`
BEGIN;
SET LOCAL lockwait_timeout = 5000;
-- openGauss installations used by the course also support this catalog check.
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='catalog'
   AND table_name='review' AND column_name='author_display_name') THEN
  ALTER TABLE catalog.review ADD COLUMN author_display_name varchar(100);
 END IF;
END $$;
LOCK TABLE catalog.category, catalog.author, catalog.book, catalog.book_author,
           catalog.media, loan.book_snapshot, loan.book_copy IN SHARE ROW EXCLUSIVE MODE;

CREATE TEMP TABLE IF NOT EXISTS demo_books (pos integer PRIMARY KEY, book_id bigint NOT NULL UNIQUE)
  ON COMMIT PRESERVE ROWS;
TRUNCATE TABLE pg_temp.demo_books;
CREATE TEMP TABLE IF NOT EXISTS enrich_editions (
  pos integer PRIMARY KEY, isbn varchar(13) NOT NULL UNIQUE, title varchar(200) NOT NULL,
  category_name varchar(100) NOT NULL, publisher varchar(100) NOT NULL, publish_year integer NOT NULL,
  summary varchar(1000) NOT NULL, book_id bigint, is_new boolean DEFAULT false NOT NULL
) ON COMMIT DELETE ROWS;
TRUNCATE TABLE pg_temp.enrich_editions;
-- Sources (same order): https://hotbook.nbt.edu.cn/nbt/?id=37850&what=detail
-- https://www.ituring.com.cn/book/1229  https://www.ituring.com.cn/book/1018
-- https://item.xhsd.com/items/110000104752377  https://item.xhsd.com/items/1010000100384953
-- https://ci.nii.ac.jp/ncid/BB14285894  https://ci.nii.ac.jp/ncid/BB17196178
-- https://item.xhsd.com/items/110000104732643
INSERT INTO enrich_editions(pos,isbn,title,category_name,publisher,publish_year,summary) VALUES
  (1,'9787115447630','算法图解','计算机','人民邮电出版社',2017,'从猜数和查字典这样的例子出发，借助图示理解二分查找、递归、图和动态规划。'),
  (2,'9787115351531','图解HTTP','计算机','人民邮电出版社',2014,'沿着浏览器发出请求的过程，认识 HTTP 报文、状态码、缓存和身份认证。'),
  (3,'9787115318978','图解TCP/IP（第5版）','计算机','人民邮电出版社',2013,'围绕数据包的旅程，逐层说明寻址、路由、传输和应用协议如何协作。'),
  (4,'9787111785095','编码：隐匿在计算机软硬件背后的语言（原书第2版）','计算机','机械工业出版社',2025,'从通信符号和简单电路出发，一步步搭建逻辑门、存储器与处理器。'),
  (5,'9787108018809','我们仨','文学','生活·读书·新知三联书店',2003,'杨绛以梦境与回忆交织的方式，记下与钱锺书、钱瑗相守的一家三口。'),
  (6,'9787506365680','许三观卖血记','文学','作家出版社',2012,'许三观一次次走进血站。故事通过他的家庭日常，讲述普通人如何在窘困年代照料彼此。'),
  (7,'9787020042494','小王子','文学','人民文学出版社',2003,'飞行员在沙漠中遇见一位来自小行星的旅行者，听他说起玫瑰、狐狸与告别。'),
  (8,'9787569076134','骆驼祥子','文学','四川大学出版社',2025,'北平的人力车夫祥子盼望拥有一辆自己的车。一次次攒钱与失去，勾勒出他的命运。');

CREATE TEMP TABLE IF NOT EXISTS enrich_writers (
  pos integer NOT NULL, author_name varchar(100) NOT NULL, PRIMARY KEY(pos,author_name)
) ON COMMIT DELETE ROWS;
TRUNCATE TABLE pg_temp.enrich_writers;
INSERT INTO enrich_writers VALUES
  (1,'Aditya Bhargava'),(2,'上野宣'),(3,'竹下隆史'),(3,'村山公保'),(3,'荒井透'),(3,'苅田幸雄'),
  (4,'查尔斯·佩措尔德'),(5,'杨绛'),(6,'余华'),(7,'安东尼·德·圣埃克苏佩里'),(8,'老舍');

-- Refuse collisions with unrelated holdings, including their hyphenated ISBNs and soft-deleted rows.
-- A project-specific physical barcode created in this same transaction identifies earlier runs.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM enrich_editions e JOIN catalog.book b ON translate(b.isbn, 'x- ', 'x')=e.isbn
    WHERE b.deleted OR b.title<>e.title OR NOT EXISTS (
      SELECT 1 FROM loan.book_copy c WHERE c.book_id=b.book_id AND c.barcode='DEMO26-'||e.isbn||'-01')
  ) OR EXISTS (
    SELECT e.pos FROM enrich_editions e JOIN catalog.book b ON translate(b.isbn,'x- ','x')=e.isbn
    GROUP BY e.pos HAVING count(*)>1
  ) THEN
    RAISE EXCEPTION 'Existing edition conflicts with this seed. All changes must be rolled back.';
  END IF;
END $$;
UPDATE enrich_editions e SET book_id=b.book_id
FROM catalog.book b WHERE translate(b.isbn,'x- ','x')=e.isbn;
WITH pending AS (
  SELECT pos, row_number() OVER (ORDER BY pos) AS step FROM enrich_editions WHERE book_id IS NULL
), used AS (
  SELECT greatest(coalesce((SELECT max(book_id) FROM catalog.book),0),
                  coalesce((SELECT max(book_id) FROM loan.book_snapshot),0),
                  coalesce((SELECT max(book_id) FROM loan.book_copy),0)) AS last_id
)
UPDATE enrich_editions e SET book_id=u.last_id+p.step, is_new=true
FROM pending p, used u WHERE e.pos=p.pos;

-- Existing authors and categories are shared read-only, even when names repeat in the legacy catalog.
WITH needed AS (
  SELECT DISTINCT e.category_name FROM enrich_editions e WHERE e.is_new AND NOT EXISTS (
    SELECT 1 FROM catalog.category c WHERE c.category_name=e.category_name AND NOT c.deleted)
)
INSERT INTO catalog.category(category_id,category_name,updated_at,deleted)
SELECT (SELECT coalesce(max(category_id),0) FROM catalog.category)+row_number() OVER (ORDER BY category_name),
       category_name,localtimestamp,false FROM needed;
WITH needed AS (
  SELECT DISTINCT w.author_name FROM enrich_writers w JOIN enrich_editions e ON e.pos=w.pos
  WHERE e.is_new AND NOT EXISTS (
    SELECT 1 FROM catalog.author a WHERE a.author_name=w.author_name AND NOT a.deleted)
)
INSERT INTO catalog.author(author_id,author_name,updated_at,deleted)
SELECT (SELECT coalesce(max(author_id),0) FROM catalog.author)+row_number() OVER (ORDER BY author_name),
       author_name,localtimestamp,false FROM needed;

INSERT INTO catalog.book(book_id,isbn,title,category_id,updated_at,deleted,publisher,publish_year,summary,total_copies)
SELECT e.book_id,e.isbn,e.title,
       (SELECT min(c.category_id) FROM catalog.category c WHERE NOT c.deleted AND c.category_name=e.category_name),
       localtimestamp,false,e.publisher,e.publish_year,e.summary,6
FROM enrich_editions e WHERE e.is_new;
INSERT INTO catalog.book_author(book_id,author_id)
SELECT e.book_id,(SELECT min(a.author_id) FROM catalog.author a WHERE NOT a.deleted AND a.author_name=w.author_name)
FROM enrich_editions e JOIN enrich_writers w ON w.pos=e.pos WHERE e.is_new;
INSERT INTO catalog.media(media_id,book_id,file_url,updated_at,deleted)
SELECT (SELECT coalesce(max(media_id),0) FROM catalog.media)+row_number() OVER (ORDER BY e.pos),
       e.book_id,'covers/'||e.isbn||'.jpg',localtimestamp,false
FROM enrich_editions e WHERE e.is_new;
INSERT INTO loan.book_snapshot(book_id,title,isbn,updated_at)
SELECT book_id,title,isbn,localtimestamp FROM enrich_editions WHERE is_new;
INSERT INTO loan.book_copy(copy_id,book_id,barcode,status,updated_at)
SELECT (SELECT coalesce(max(copy_id),0) FROM loan.book_copy)+row_number() OVER (ORDER BY e.pos, n.seq),
       e.book_id,'DEMO26-'||e.isbn||'-'||lpad(CAST(n.seq AS varchar),2,'0'),'AVAILABLE',localtimestamp
FROM enrich_editions e CROSS JOIN generate_series(1,6) n(seq) WHERE e.is_new;
INSERT INTO demo_books(pos,book_id) SELECT pos,book_id FROM enrich_editions;
SELECT d.pos,d.book_id,b.isbn,b.title FROM demo_books d JOIN catalog.book b ON b.book_id=d.book_id ORDER BY d.pos;

CREATE TEMP TABLE de26_titles(pos int PRIMARY KEY,title_prefix varchar(80));
INSERT INTO de26_titles VALUES (1,'算法图解'),(2,'图解HTTP'),(3,'图解TCP/IP'),(4,'编码'),(5,'我们仨'),(6,'许三观卖血记'),(7,'小王子'),(8,'骆驼祥子');
DO $$ BEGIN
 IF (SELECT count(*) FROM demo_books) <> 8 OR
    (SELECT count(DISTINCT d.book_id) FROM demo_books d JOIN de26_titles t ON t.pos=d.pos
     JOIN catalog.book b ON b.book_id=d.book_id AND NOT b.deleted
     JOIN loan.book_snapshot s ON s.book_id=d.book_id
     WHERE replace(lower(b.title),' ','') LIKE replace(lower(t.title_prefix),' ','') || '%') <> 8
 THEN RAISE EXCEPTION 'DEMO_BOOK_SET_INCORRECT'; END IF;
 IF (SELECT count(*) FROM iam.app_role WHERE role_code='READER')<>1 THEN RAISE EXCEPTION 'READER_ROLE_MISSING'; END IF;
END $$;

-- Borrower-facing names are a narrow projection; loan readers need no access to iam.
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='loan'
  AND table_name='borrower_account' AND column_name='public_display_name') THEN
  ALTER TABLE loan.borrower_account ADD COLUMN public_display_name varchar(100);
 END IF;
END $$;
-- Disabled logins and an unmatchable password sentinel identify sample-only readers.
-- User IDs follow the live identity-service convention under the same writer lock.
LOCK TABLE iam.app_user IN SHARE ROW EXCLUSIVE MODE;
CREATE TEMP TABLE de26_people AS
 SELECT n, 'bit_demo26_r' || lpad(n::text,2,'0') AS uname, nickname AS label, previous_nick, previous_fullname
 FROM (VALUES (1,'阿栗','纸间松风','陈思远'),(2,'半糖乌龙','晚归的鸽子','周宁'),(3,'小卷毛','阿栗','李嘉欣'),(4,'书签掉了','半盏清茶','顾文清'),(5,'木木','慢慢翻页','程昕'),(6,'今天读几页','小满','赵雨桐'),(7,'北窗','北窗听雨','许知行'),(8,'蓝墨水','蓝墨水','梁悦'),(9,'山雀','山雀','韩若琳'),(10,'阿舟','白舟','宋明轩'),(11,'橘子汽水','橘子汽水','唐婧'),(12,'小满','青禾','沈一帆')) AS v(n,nickname,previous_nick,previous_fullname);
DO $$ BEGIN
 IF EXISTS (SELECT 1 FROM iam.app_user u JOIN de26_people p ON p.uname=u.username
     WHERE u.password_hash<>'!BIT-DEMO-202612-SYNTHETIC!' OR u.enabled OR u.deleted)
 THEN RAISE EXCEPTION 'DEMO_READER_NAME_IN_USE'; END IF;
END $$;
INSERT INTO iam.app_user(user_id,username,password_hash,display_name,enabled,updated_at,deleted)
 SELECT (SELECT coalesce(max(user_id),0) FROM iam.app_user)+row_number() OVER(ORDER BY p.n),
        p.uname,'!BIT-DEMO-202612-SYNTHETIC!',p.label,false,localtimestamp,false
 FROM de26_people p WHERE NOT EXISTS (SELECT 1 FROM iam.app_user u WHERE u.username=p.uname);
UPDATE iam.app_user u SET display_name=p.label,updated_at=localtimestamp
 FROM de26_people p WHERE u.username=p.uname AND u.password_hash='!BIT-DEMO-202612-SYNTHETIC!'
 AND NOT u.enabled AND NOT u.deleted AND btrim(u.display_name) IN(p.label,p.uname,'','课程演示读者 '||lpad(p.n::text,2,'0'),p.previous_nick,p.previous_fullname) AND u.display_name IS DISTINCT FROM p.label;
CREATE TEMP TABLE de26_readers AS
 SELECT p.n,u.user_id,u.display_name,u.updated_at FROM de26_people p JOIN iam.app_user u ON u.username=p.uname;
INSERT INTO iam.user_role(user_id,role_id)
 SELECT r.user_id,k.role_id FROM de26_readers r CROSS JOIN iam.app_role k
 WHERE k.role_code='READER' AND NOT EXISTS (SELECT 1 FROM iam.user_role old WHERE old.user_id=r.user_id AND old.role_id=k.role_id);
INSERT INTO loan.borrower_account(user_id,max_loan_count,active,updated_at)
 SELECT r.user_id,5,true,localtimestamp FROM de26_readers r WHERE NOT EXISTS (SELECT 1 FROM loan.borrower_account x WHERE x.user_id=r.user_id);
UPDATE loan.borrower_account a SET public_display_name=r.display_name FROM de26_readers r JOIN de26_people p ON p.n=r.n
 WHERE a.user_id=r.user_id AND r.display_name=p.label AND a.public_display_name IS DISTINCT FROM r.display_name;
-- Snapshot chosen display names only. Rows without a publishable name retain NULL.
-- An IAM login name may itself have been used by older data as a placeholder.
UPDATE loan.borrower_account a SET public_display_name=btrim(u.display_name)
 FROM iam.app_user u WHERE u.user_id=a.user_id AND NOT u.deleted
 AND nullif(btrim(u.display_name),'') IS NOT NULL AND lower(btrim(u.display_name))<>lower(btrim(u.username))
 AND (nullif(btrim(a.public_display_name),'') IS NULL OR lower(btrim(a.public_display_name))=lower(btrim(u.username)))
 AND a.public_display_name IS DISTINCT FROM btrim(u.display_name);
INSERT INTO report.reader_dim(user_id,display_name,role_code,source_updated_at,synced_at,deleted)
 SELECT r.user_id,r.display_name,'READER',r.updated_at,localtimestamp,false FROM de26_readers r
 WHERE NOT EXISTS (SELECT 1 FROM report.reader_dim x WHERE x.user_id=r.user_id);
UPDATE report.reader_dim d SET display_name=r.display_name,source_updated_at=r.updated_at,synced_at=localtimestamp
 FROM de26_readers r WHERE r.user_id=d.user_id AND d.display_name IS DISTINCT FROM r.display_name;
INSERT INTO report.category_dim(category_id,category_name,source_updated_at,synced_at,deleted)
 SELECT DISTINCT c.category_id,c.category_name,c.updated_at,localtimestamp,c.deleted
 FROM demo_books d JOIN catalog.book b ON b.book_id=d.book_id JOIN catalog.category c ON c.category_id=b.category_id
 WHERE NOT EXISTS (SELECT 1 FROM report.category_dim x WHERE x.category_id=c.category_id);
INSERT INTO report.book_dim(book_id,title,isbn,category_id,author_names,source_updated_at,synced_at,deleted)
 SELECT b.book_id,b.title,b.isbn,b.category_id,
 coalesce((SELECT string_agg(a.author_name,', ' ORDER BY a.author_id) FROM catalog.book_author ba JOIN catalog.author a ON a.author_id=ba.author_id WHERE ba.book_id=b.book_id AND NOT a.deleted),''),
 b.updated_at,localtimestamp,b.deleted FROM demo_books d JOIN catalog.book b ON b.book_id=d.book_id
 WHERE NOT EXISTS (SELECT 1 FROM report.book_dim x WHERE x.book_id=d.book_id);

-- Copy slots 1..4 receive completed loans; selected titles also use slot 5 for an open loan.
-- Loans use a stable request key. Only new transactions get synthetic dates.
CREATE TEMP TABLE de26_plan AS
 SELECT d.pos, k.slot, d.book_id, r.user_id, c.copy_id, k.slot<5 AS finished,
  'BITDEMO26-B-'||b.isbn||'-'||k.slot AS bkey, 'BITDEMO26-R-'||b.isbn||'-'||k.slot AS rkey,
  localtimestamp-(CASE WHEN k.slot=5 THEN 2+d.pos%3 ELSE (6-k.slot)*8+d.pos%6 END)*interval '1 day'
    -(d.pos*11+k.slot)*interval '1 minute' AS borrowed_on
 FROM demo_books d JOIN catalog.book b ON b.book_id=d.book_id
 CROSS JOIN (SELECT generate_series(1,5) AS slot) k
 JOIN loan.book_copy c ON c.book_id=d.book_id AND c.barcode='DEMO26-'||replace(b.isbn,'-','')||'-'||lpad(k.slot::text,2,'0')
 JOIN de26_readers r ON r.n=1+((d.pos*2+k.slot-1)%12)
 WHERE k.slot<=2+(d.pos%3) OR (k.slot=5 AND d.pos IN (2,5,8));
DO $$ BEGIN
 IF (SELECT count(*) FROM de26_plan)<>28 OR (SELECT count(DISTINCT copy_id) FROM de26_plan)<>28
 THEN RAISE EXCEPTION 'DEMO_DEDICATED_COPY_COUNT_OR_BARCODE_MISMATCH'; END IF;
END $$;
LOCK TABLE loan.request_dedup IN EXCLUSIVE MODE;
CREATE TEMP TABLE de26_events AS
 SELECT p.*,coalesce(prev.loan_id,(SELECT greatest(6,coalesce(max(loan_id),0)) FROM loan.loan_record)+row_number() OVER(ORDER BY p.pos,p.slot)) AS loan_id,
 prev.request_no IS NULL AS fresh FROM de26_plan p LEFT JOIN loan.request_dedup prev ON prev.request_no=p.bkey;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM de26_events e LEFT JOIN loan.loan_record l ON l.loan_id=e.loan_id
   LEFT JOIN loan.request_dedup d ON d.request_no=e.bkey
   WHERE NOT e.fresh AND (l.loan_id IS NULL OR l.user_id<>e.user_id OR l.book_id<>e.book_id OR l.copy_id<>e.copy_id OR l.deleted OR d.user_id<>3 OR d.operation_type<>'BORROW'
      OR (e.finished AND (l.status<>'RETURNED' OR NOT EXISTS (SELECT 1 FROM loan.request_dedup v WHERE v.request_no=e.rkey AND v.loan_id=e.loan_id AND v.operation_type='RETURN')))))
 THEN RAISE EXCEPTION 'DEMO_REQUEST_COLLISION'; END IF;
 IF EXISTS(SELECT 1 FROM de26_events e JOIN loan.book_copy c ON c.copy_id=e.copy_id
  WHERE e.fresh AND (c.status<>'AVAILABLE' OR EXISTS(SELECT 1 FROM loan.loan_record l WHERE l.copy_id=e.copy_id)))
 THEN RAISE EXCEPTION 'DEMO_COPY_ALREADY_USED'; END IF;
END $$;
GRANT SELECT ON de26_events TO db_loan_librarian01;
SET LOCAL SESSION AUTHORIZATION db_loan_librarian01 PASSWORD :'bit_seed_librarian_pw';
DO $$ DECLARE e record; BEGIN
 IF session_user<>'db_loan_librarian01' THEN RAISE EXCEPTION 'INCORRECT_LOAN_SESSION'; END IF;
 FOR e IN SELECT * FROM de26_events WHERE fresh ORDER BY pos,slot LOOP
  PERFORM loan.sp_borrow_copy(e.user_id,e.copy_id,21,e.bkey::varchar,e.loan_id);
  IF e.finished THEN PERFORM loan.sp_return_copy(e.loan_id,e.rkey::varchar); END IF;
 END LOOP;
END $$;
RESET SESSION AUTHORIZATION;

-- Preserve the procedures' monotonic updated_at cursor for the incremental report API.
-- The actual trigger already wrote audit rows. Change only dates of this transaction's own fixtures.
UPDATE loan.loan_record l SET borrowed_at=e.borrowed_on,due_at=e.borrowed_on+interval '21 days',
 returned_at=CASE WHEN e.finished THEN e.borrowed_on+(3+e.pos%4)*interval '1 day' ELSE NULL END
 FROM de26_events e WHERE e.fresh AND l.loan_id=e.loan_id AND l.user_id=e.user_id AND l.copy_id=e.copy_id;
UPDATE loan.request_dedup d SET created_at=CASE WHEN d.operation_type='BORROW' THEN e.borrowed_on ELSE e.borrowed_on+(3+e.pos%4)*interval '1 day' END
 FROM de26_events e WHERE e.fresh AND d.loan_id=e.loan_id AND d.request_no IN (e.bkey,e.rkey);
UPDATE loan.loan_audit a SET created_at=d.created_at FROM loan.request_dedup d,de26_events e
 WHERE e.fresh AND d.loan_id=e.loan_id AND a.loan_id=e.loan_id AND a.request_no=d.request_no AND d.request_no IN(e.bkey,e.rkey);

CREATE TEMP TABLE de26_notes(pos int PRIMARY KEY, note_a varchar(350),note_b varchar(350),note_c varchar(350),note_d varchar(350));
INSERT INTO de26_notes VALUES
(1,'把二分查找画成缩小的数字区间之后，才看清楚每轮为什么能排除一半。','图示让我分清了广度优先搜索找最少步数和给路径加权之间的区别。','递归那一节我照着画了调用栈，基线条件比背代码好懂。','跟着例子手算了一次背包问题，表格里每个格子的含义清楚多了。'),
(2,'把请求头和响应头分开看，终于能解释浏览器为什么回了 304。','对照浏览器的网络面板看状态码示例，比单记 200 和 404 有意思。','读完 Cookie 这一节才意识到，无状态协议也能靠额外信息维持登录。','代理和缓存的图很直观，适合在写完第一个网站后回头读。'),
(3,'分层图让我理清了交换机、路由器和端口分别负责什么。','把 ARP 的例子按顺序画出来，才明白拿到 IP 后为什么还要找 MAC。','TCP 的确认与重传章节解答了我对“可靠”究竟靠什么实现的疑问。','顺着 DNS 解析的例子读，比独立背协议名容易记住。'),
(4,'从手电筒传信读到门电路，抽象的二进制第一次有了摸得着的起点。','最喜欢把开关组合成加法器的过程，自己在纸上算通了进位。','从摩尔斯电码走到逻辑门的安排很耐心，前面的例子后面用得上。','时钟和存储的部分要慢读，画出几个周期后，机器状态就连贯起来了。'),
(5,'梦境和现实互相映照，读到一家人的日常小事，比大段议论更难忘。','最打动我的是平实的口吻，回忆里的幽默和告别并排出现。','书中一再出现的旅途让我想到，家有时更像彼此相伴的一段路。','读完又翻回开头，那场梦在知道后面的故事以后有了另一层意味。'),
(6,'一次次卖血看似重复，每次为了谁却不同，人物的变化就藏在这里。','饭馆里的固定点单像个小仪式，越往后读越感到心酸。','对话很短，人物间夹杂的赌气和牵挂却写得清楚。','把几次卖血的原因并排记下来，更能理解许三观怎样看待家人。'),
(7,'狐狸谈驯养的段落让我停下来，特别之处来自一起度过的时间。','第二次读才发现不同星球上的大人，各自有一套很认真又荒唐的逻辑。','玫瑰的自尊和小王子的迟疑写得很轻，却是我最容易代入的地方。','沙漠里的水井让抽象的珍惜落到了具体的场景里。'),
(8,'几次买车和失车串起了祥子的变化，城市对个人的压力越来越具体。','街景不只是背景，天气和道路都在影响拉车人的每一天。','虎妞和小福子的处境很不同，放在同一座城里看更有感触。','再读开头祥子看待新车的眼光，与后来的沉默相对照，很有冲击力。');
LOCK TABLE catalog.review IN SHARE ROW EXCLUSIVE MODE;
UPDATE catalog.review x SET author_display_name=r.display_name,
 content=CASE WHEN x.content LIKE '【课程演示】%' THEN substr(x.content,char_length('【课程演示】')+1) ELSE x.content END
 FROM de26_events e JOIN de26_readers r ON r.user_id=e.user_id JOIN loan.loan_record l ON l.loan_id=e.loan_id
 WHERE e.finished AND l.user_id=e.user_id AND l.book_id=e.book_id AND l.copy_id=e.copy_id AND l.status='RETURNED'
 AND x.book_id=e.book_id AND x.user_id=e.user_id AND x.created_at=l.returned_at+interval '3 hours'
 AND (x.author_display_name IS DISTINCT FROM r.display_name OR x.content LIKE '【课程演示】%');
INSERT INTO catalog.review(review_id,book_id,user_id,rating,author_display_name,content,created_at,updated_at,deleted)
 SELECT (SELECT coalesce(max(review_id),0) FROM catalog.review)+row_number() OVER (ORDER BY e.pos,e.slot),
 e.book_id,e.user_id,CASE WHEN (e.pos+e.slot)%7=0 THEN 3 ELSE 4+(e.pos+e.slot)%2 END,
 r.display_name, CASE e.slot WHEN 1 THEN n.note_a WHEN 2 THEN n.note_b WHEN 3 THEN n.note_c ELSE n.note_d END,
 l.returned_at+interval '3 hours',l.returned_at+interval '3 hours',false
 FROM de26_events e JOIN de26_notes n ON n.pos=e.pos JOIN de26_readers r ON r.user_id=e.user_id JOIN loan.loan_record l ON l.loan_id=e.loan_id
 WHERE e.finished AND l.status='RETURNED'
 AND NOT EXISTS(SELECT 1 FROM catalog.review x WHERE x.user_id=e.user_id AND x.book_id=e.book_id AND NOT x.deleted);
DO $$ BEGIN
 IF (SELECT count(*) FROM de26_events e JOIN loan.loan_record l ON l.loan_id=e.loan_id AND l.user_id=e.user_id AND l.book_id=e.book_id AND l.copy_id=e.copy_id AND NOT l.deleted)<>28 OR
 (SELECT count(*) FROM de26_events e JOIN catalog.review r ON r.book_id=e.book_id AND r.user_id=e.user_id AND NOT r.deleted AND r.rating BETWEEN 1 AND 5 JOIN de26_readers p ON p.user_id=e.user_id AND r.author_display_name=p.display_name WHERE e.finished)<>25 OR
 (SELECT count(*) FROM de26_events e JOIN loan.loan_audit a ON a.loan_id=e.loan_id AND a.operator_user_id=3 AND a.request_no IN(e.bkey,e.rkey))<>53
 THEN RAISE EXCEPTION 'DEMO_FIXTURE_VERIFICATION_FAILED'; END IF;
END $$;
SELECT (SELECT count(*) FROM de26_readers) AS demo_readers,
 (SELECT count(*) FROM de26_events WHERE fresh) AS loans_added_this_run,
 (SELECT count(*) FROM de26_events WHERE finished) AS completed_sample_loans,
 (SELECT count(*) FROM de26_events WHERE NOT finished) AS initially_open_sample_loans;

COMMIT;
\unset bit_seed_librarian_pw

-- 本批次书目封面来源（按 ISBN）：
-- 9787020042494  https://www.dushuguan.com/book/40155701/
-- 9787108018809  https://item.xhsd.com/items/1010000100384953
-- 9787111785095  https://item.xhsd.com/items/110000104752377
-- 9787115318978  https://item.xhsd.com/items/1010000103333009
-- 9787115351531  https://item.xhsd.com/items/110000103214149
-- 9787115447630  https://item.xhsd.com/items/1010000102514806
-- 9787506365680  https://item.xhsd.com/items/1010000103295113
-- 9787569076134  https://item.xhsd.com/items/110000104732643
