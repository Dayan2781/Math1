-- Гэрийн даалгавар шалгах апп: Supabase (Postgres) схем
-- Хүснэгтүүдэд anon шууд хандахгүй (RLS, policy байхгүй). Бүх үйлдэл доорх функцээр.

create extension if not exists pgcrypto with schema extensions;

create table if not exists public.hw_settings (
  key text primary key,
  value text not null
);

create table if not exists public.hw_courses (
  id serial primary key,
  code text not null unique,
  name text not null,
  task_count int not null default 16 check (task_count between 1 and 60),
  required int not null default 9 check (required >= 1),
  points numeric not null default 7,
  task_titles text[],
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.hw_students (
  course_id int not null references public.hw_courses(id) on delete cascade,
  sisi text not null,
  name text not null default '',
  primary key (course_id, sisi)
);

create table if not exists public.hw_marks (
  course_id int not null,
  sisi text not null,
  task int not null,
  done boolean not null default false,
  percent int check (percent between 0 and 100),
  updated_at timestamptz not null default now(),
  primary key (course_id, sisi, task),
  foreign key (course_id, sisi) references public.hw_students(course_id, sisi) on delete cascade
);

create table if not exists public.hw_checks (
  course_id int not null,
  sisi text not null,
  task int not null,
  result int check (result between 0 and 100),
  score numeric,
  note text,
  picked_at timestamptz not null default now(),
  graded_at timestamptz,
  primary key (course_id, sisi),
  foreign key (course_id, sisi) references public.hw_students(course_id, sisi) on delete cascade
);

alter table public.hw_settings enable row level security;
alter table public.hw_courses  enable row level security;
alter table public.hw_students enable row level security;
alter table public.hw_marks    enable row level security;
alter table public.hw_checks   enable row level security;
revoke all on public.hw_settings, public.hw_courses, public.hw_students, public.hw_marks, public.hw_checks from anon, authenticated;

-- ---------- туслах ----------
create or replace function public.hw_norm(p text) returns text
language sql immutable set search_path = '' as $$ select upper(regexp_replace(coalesce(p,''), '\s', '', 'g')) $$;

create or replace function public.hw_assert_teacher(p_pass text) returns void
language plpgsql security definer set search_path = '' as $$
declare h text;
begin
  select value into h from public.hw_settings where key = 'teacher_hash';
  if h is null or p_pass is null or extensions.crypt(p_pass, h) <> h then
    raise exception 'Багшийн нууц үг буруу' using errcode = '28P01';
  end if;
end $$;

create or replace function public.hw_task_list(c public.hw_courses) returns jsonb
language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('task', t, 'title',
           coalesce(nullif(c.task_titles[t], ''), 'Гэрийн даалгавар ' || t)) order by t), '[]'::jsonb)
  from generate_series(1, c.task_count) t
$$;

-- ---------- оюутан ----------
create or replace function public.hw_student_courses(p_sisi text)
returns table(course_id int, code text, name text, student_name text)
language sql stable security definer set search_path = '' as $$
  select c.id, c.code, c.name, s.name
  from public.hw_students s join public.hw_courses c on c.id = s.course_id
  where s.sisi = public.hw_norm(p_sisi) and c.active
  order by c.name
$$;

create or replace function public.hw_student_tasks(p_sisi text, p_course int) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_sisi text := public.hw_norm(p_sisi); c public.hw_courses; s public.hw_students; r jsonb;
begin
  select * into s from public.hw_students where course_id = p_course and sisi = v_sisi;
  if not found then raise exception 'Энэ SISI код тухайн хичээлд бүртгэлгүй байна'; end if;
  select * into c from public.hw_courses where id = p_course;
  select jsonb_build_object(
    'course', jsonb_build_object('id', c.id, 'code', c.code, 'name', c.name,
        'task_count', c.task_count, 'required', c.required, 'points', c.points),
    'student', jsonb_build_object('sisi', s.sisi, 'name', s.name),
    'tasks', (select jsonb_agg(t || jsonb_build_object('done', coalesce(m.done,false), 'percent', m.percent) order by (t->>'task')::int)
              from jsonb_array_elements(public.hw_task_list(c)) t
              left join public.hw_marks m on m.course_id = c.id and m.sisi = v_sisi and m.task = (t->>'task')::int),
    'check', (select jsonb_build_object('task', k.task, 'result', k.result, 'score', k.score, 'note', k.note, 'graded', k.graded_at is not null)
              from public.hw_checks k where k.course_id = c.id and k.sisi = v_sisi)
  ) into r;
  return r;
end $$;

create or replace function public.hw_student_save(p_sisi text, p_course int, p_task int, p_done boolean, p_percent int)
returns void language plpgsql security definer set search_path = '' as $$
declare v_sisi text := public.hw_norm(p_sisi); n int;
begin
  if not exists (select 1 from public.hw_students where course_id = p_course and sisi = v_sisi) then
    raise exception 'Энэ SISI код тухайн хичээлд бүртгэлгүй байна';
  end if;
  if exists (select 1 from public.hw_checks where course_id = p_course and sisi = v_sisi) then
    raise exception 'Таны даалгаврыг шалгаж эхэлсэн тул өөрчлөх боломжгүй';
  end if;
  select task_count into n from public.hw_courses where id = p_course and active;
  if n is null or p_task < 1 or p_task > n then raise exception 'Буруу даалгаврын дугаар'; end if;
  if p_percent is not null and (p_percent < 0 or p_percent > 100) then raise exception 'Хувь 0-100 байх ёстой'; end if;
  insert into public.hw_marks(course_id, sisi, task, done, percent, updated_at)
  values (p_course, v_sisi, p_task, coalesce(p_done,false), case when p_done then p_percent end, now())
  on conflict (course_id, sisi, task) do update
    set done = excluded.done, percent = excluded.percent, updated_at = now();
end $$;

-- ---------- багш ----------
create or replace function public.hw_t_login(p_pass text) returns boolean
language plpgsql security definer set search_path = '' as $$
begin perform public.hw_assert_teacher(p_pass); return true; end $$;

create or replace function public.hw_t_set_password(p_pass text, p_new text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.hw_assert_teacher(p_pass);
  if length(coalesce(p_new,'')) < 8 then raise exception 'Шинэ нууц үг 8-аас доошгүй тэмдэгт'; end if;
  update public.hw_settings set value = extensions.crypt(p_new, extensions.gen_salt('bf', 10)) where key = 'teacher_hash';
end $$;

create or replace function public.hw_t_courses(p_pass text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform public.hw_assert_teacher(p_pass);
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'code', c.code, 'name', c.name,
      'task_count', c.task_count, 'required', c.required, 'points', c.points, 'active', c.active,
      'task_titles', c.task_titles,
      'students', (select count(*) from public.hw_students s where s.course_id = c.id)) order by c.name)
    from public.hw_courses c), '[]'::jsonb);
end $$;

create or replace function public.hw_t_save_course(p_pass text, p_id int, p_code text, p_name text,
  p_task_count int, p_required int, p_points numeric, p_titles text[], p_active boolean) returns int
language plpgsql security definer set search_path = '' as $$
declare v_id int;
begin
  perform public.hw_assert_teacher(p_pass);
  if p_required > p_task_count then raise exception 'Шаардлагатай тоо нийт даалгавраас их байж болохгүй'; end if;
  if p_id is null then
    insert into public.hw_courses(code, name, task_count, required, points, task_titles, active)
    values (trim(p_code), trim(p_name), p_task_count, p_required, p_points, p_titles, coalesce(p_active,true))
    returning id into v_id;
  else
    update public.hw_courses set code = trim(p_code), name = trim(p_name), task_count = p_task_count,
      required = p_required, points = p_points, task_titles = p_titles, active = coalesce(p_active,true)
    where id = p_id returning id into v_id;
  end if;
  return v_id;
end $$;

-- p_rows: [{"sisi":"...","name":"..."}]
create or replace function public.hw_t_add_students(p_pass text, p_course int, p_rows jsonb) returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  perform public.hw_assert_teacher(p_pass);
  insert into public.hw_students(course_id, sisi, name)
  select p_course, public.hw_norm(r->>'sisi'), coalesce(trim(r->>'name'), '')
  from jsonb_array_elements(p_rows) r
  where public.hw_norm(r->>'sisi') <> ''
  on conflict (course_id, sisi) do update set name = case when excluded.name <> '' then excluded.name else public.hw_students.name end;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.hw_t_remove_student(p_pass text, p_course int, p_sisi text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.hw_assert_teacher(p_pass);
  delete from public.hw_students where course_id = p_course and sisi = public.hw_norm(p_sisi);
end $$;

create or replace function public.hw_t_overview(p_pass text, p_course int) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform public.hw_assert_teacher(p_pass);
  return coalesce((select jsonb_agg(jsonb_build_object(
      'sisi', s.sisi, 'name', s.name,
      'marks', (select coalesce(jsonb_object_agg(m.task, m.percent), '{}'::jsonb) from public.hw_marks m
                where m.course_id = s.course_id and m.sisi = s.sisi and m.done),
      'check', (select jsonb_build_object('task', k.task, 'result', k.result, 'score', k.score, 'note', k.note,
                'graded', k.graded_at is not null) from public.hw_checks k where k.course_id = s.course_id and k.sisi = s.sisi)
    ) order by s.name, s.sisi)
    from public.hw_students s where s.course_id = p_course), '[]'::jsonb);
end $$;

-- Хийсэн гэж тэмдэглэсэн даалгавраас санамсаргүй нэгийг сонгоно (p_task өгвөл түүнийг)
create or replace function public.hw_t_pick(p_pass text, p_course int, p_sisi text, p_task int default null) returns int
language plpgsql security definer set search_path = '' as $$
declare v_sisi text := public.hw_norm(p_sisi); v_task int;
begin
  perform public.hw_assert_teacher(p_pass);
  if p_task is not null then
    v_task := p_task;
  else
    select task into v_task from public.hw_marks
    where course_id = p_course and sisi = v_sisi and done order by random() limit 1;
    if v_task is null then raise exception 'Оюутан хийсэн даалгавар тэмдэглээгүй байна'; end if;
  end if;
  insert into public.hw_checks(course_id, sisi, task) values (p_course, v_sisi, v_task)
  on conflict (course_id, sisi) do update set task = excluded.task, result = null, score = null,
    graded_at = null, picked_at = now();
  return v_task;
end $$;

create or replace function public.hw_t_grade(p_pass text, p_course int, p_sisi text, p_result int, p_score numeric, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.hw_assert_teacher(p_pass);
  update public.hw_checks set result = p_result, score = p_score, note = nullif(trim(p_note), ''), graded_at = now()
  where course_id = p_course and sisi = public.hw_norm(p_sisi);
  if not found then raise exception 'Эхлээд шалгах даалгавраа сонгоно уу'; end if;
end $$;

create or replace function public.hw_t_reset_check(p_pass text, p_course int, p_sisi text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.hw_assert_teacher(p_pass);
  delete from public.hw_checks where course_id = p_course and sisi = public.hw_norm(p_sisi);
end $$;

-- Эрх: зөвхөн hw_ функцүүдэд хамаарна. Туслах функцүүд хаалттай, нийтийн функцүүд anon-д нээлттэй
revoke execute on function public.hw_assert_teacher(text) from public, anon, authenticated;
revoke execute on function public.hw_task_list(public.hw_courses) from public, anon, authenticated;
do $$ declare f text; begin
  foreach f in array array[
    'hw_student_courses(text)', 'hw_student_tasks(text,int)', 'hw_student_save(text,int,int,boolean,int)',
    'hw_t_login(text)', 'hw_t_set_password(text,text)', 'hw_t_courses(text)',
    'hw_t_save_course(text,int,text,text,int,int,numeric,text[],boolean)', 'hw_t_add_students(text,int,jsonb)',
    'hw_t_remove_student(text,int,text)', 'hw_t_overview(text,int)', 'hw_t_pick(text,int,text,int)',
    'hw_t_grade(text,int,text,int,numeric,text)', 'hw_t_reset_check(text,int,text)']
  loop
    execute format('revoke execute on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;
