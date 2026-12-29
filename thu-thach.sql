-- Chạy 1 lần trong Supabase > SQL Editor, sau đó nhập words.csv vào bảng noitu_words
create table if not exists noitu_words(word text primary key);
create table if not exists noitu_daily_start(day date primary key, word text not null);
create table if not exists noitu_daily_runs(
  user_id uuid not null, day date not null, chain text[] not null,
  started_at timestamptz not null default now(), last_at timestamptz not null default now(),
  primary key(user_id, day));
create index if not exists noitu_words_first on noitu_words (split_part(word,' ',1));
-- Không có policy: trình duyệt không đọc/ghi trực tiếp được, chỉ qua các hàm bên dưới
alter table noitu_words enable row level security;
alter table noitu_daily_start enable row level security;
alter table noitu_daily_runs enable row level security;

create or replace function noitu_daily(p_syl text default null, p_begin boolean default false)
returns json language plpgsql security definer set search_path = public as $$
declare
  d date := (now() at time zone 'Asia/Ho_Chi_Minh')::date;
  uid uuid := auth.uid();
  r noitu_daily_runs; s text; w text; msg text := ''; secs int;
begin
  if uid is null then raise exception 'Cần đăng nhập'; end if;
  if p_begin then
    select word into s from noitu_daily_start where day = d;
    if s is null then
      select a.word into s from noitu_words a
       where (select count(*) from noitu_words b
              where split_part(b.word,' ',1) = split_part(a.word,' ',2)) >= 5
       order by md5(d::text || a.word) limit 1;
      if s is null then raise exception 'Chưa nhập words.csv'; end if;
      insert into noitu_daily_start values (d, s) on conflict do nothing;
      select word into s from noitu_daily_start where day = d;
    end if;
    insert into noitu_daily_runs(user_id, day, chain) values (uid, d, array[s]) on conflict do nothing;
  end if;
  select * into r from noitu_daily_runs where user_id = uid and day = d for update;
  if not found then return json_build_object('chain', null); end if;
  secs := greatest(0, ceil(120 - extract(epoch from now() - r.started_at)))::int;
  if p_syl is not null and secs > 0 then
    w := split_part(r.chain[cardinality(r.chain)],' ',2) || ' ' || lower(normalize(trim(p_syl)));
    if w = any(r.chain) then msg := 'Từ này đã dùng';
    elsif not exists(select 1 from noitu_words where word = w) then msg := 'Không có trong từ điển: ' || w;
    else
      r.chain := r.chain || w;
      update noitu_daily_runs set chain = r.chain, last_at = now() where user_id = uid and day = d;
    end if;
  end if;
  return json_build_object('chain', r.chain, 'left', secs, 'msg', msg);
end $$;

create or replace function noitu_daily_top()
returns table(name text, words int, secs int)
language sql security definer set search_path = public as $$
  select coalesce(p.display_name,'Ẩn danh'), cardinality(r.chain)-1,
         extract(epoch from r.last_at - r.started_at)::int
  from noitu_daily_runs r left join profiles p on p.user_id = r.user_id
  where r.day = (now() at time zone 'Asia/Ho_Chi_Minh')::date and cardinality(r.chain) > 1
  order by 2 desc, 3 asc limit 20
$$;
revoke execute on function noitu_daily(text,boolean), noitu_daily_top() from public, anon;
grant execute on function noitu_daily(text,boolean), noitu_daily_top() to authenticated;

-- Lưu xu, cửa hàng, chuỗi ngày, nhiệm vụ, hành trình
create table if not exists noitu_save(user_id uuid primary key references auth.users on delete cascade,
  data jsonb not null, updated_at timestamptz not null default now());
alter table noitu_save enable row level security;
drop policy if exists noitu_save_own on noitu_save;
create policy noitu_save_own on noitu_save for all to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);
grant select, insert, update on noitu_save to authenticated;

-- Bảng xếp hạng trong game: chỉ tính kết quả do máy chủ chấm (Đua ngày)
drop function if exists get_leaderboard();
create function get_leaderboard()
returns table(display_name text, avatar text, best_score int, best_chain int)
language sql security definer set search_path = public as $$
  select p.display_name, p.avatar, max(cardinality(r.chain)-1)*10, max(cardinality(r.chain)-1)
  from noitu_daily_runs r left join profiles p on p.user_id = r.user_id
  where cardinality(r.chain) > 1
  group by r.user_id, p.display_name, p.avatar
  order by 3 desc limit 20
$$;
revoke execute on function get_leaderboard() from public, anon;
grant execute on function get_leaderboard() to authenticated;
