-- W үнэлгээ тавиулах хүсэлт
alter table public.hw_courses add column if not exists w_rule text;

create table if not exists public.hw_w_requests (
  course_id int not null,
  sisi text not null,
  reason text,
  created_at timestamptz not null default now(),
  primary key (course_id, sisi),
  foreign key (course_id, sisi) references public.hw_students(course_id, sisi) on delete cascade
);
alter table public.hw_w_requests enable row level security;
revoke all on public.hw_w_requests from anon, authenticated;

create or replace function public.hw_student_w_info(p_sisi text, p_course int) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_sisi text := public.hw_norm(p_sisi);
begin
  if not exists (select 1 from public.hw_students where course_id = p_course and sisi = v_sisi) then
    raise exception 'Энэ SISI код тухайн хичээлд бүртгэлгүй байна';
  end if;
  return jsonb_build_object(
    'rule', (select w_rule from public.hw_courses where id = p_course),
    'request', (select jsonb_build_object('reason', w.reason, 'created_at', w.created_at)
                from public.hw_w_requests w where w.course_id = p_course and w.sisi = v_sisi));
end $$;

create or replace function public.hw_student_w_request(p_sisi text, p_course int, p_reason text) returns timestamptz
language plpgsql security definer set search_path = '' as $$
declare v_sisi text := public.hw_norm(p_sisi); t timestamptz;
begin
  if not exists (select 1 from public.hw_students s join public.hw_courses c on c.id = s.course_id
                 where s.course_id = p_course and s.sisi = v_sisi and c.active) then
    raise exception 'Энэ SISI код тухайн хичээлд бүртгэлгүй байна';
  end if;
  insert into public.hw_w_requests(course_id, sisi, reason) values (p_course, v_sisi, nullif(left(trim(p_reason), 1000), ''))
  on conflict (course_id, sisi) do nothing;
  select created_at into t from public.hw_w_requests where course_id = p_course and sisi = v_sisi;
  return t;
end $$;

create or replace function public.hw_t_w_clear(p_pass text, p_course int, p_sisi text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.hw_assert_teacher(p_pass);
  delete from public.hw_w_requests where course_id = p_course and sisi = public.hw_norm(p_sisi);
end $$;

create or replace function public.hw_t_set_w_rule(p_pass text, p_course int, p_rule text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.hw_assert_teacher(p_pass);
  update public.hw_courses set w_rule = nullif(trim(p_rule), '') where id = p_course;
end $$;

-- курсийн жагсаалт, нэгтгэлд W мэдээлэл нэмэх
create or replace function public.hw_t_courses(p_pass text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform public.hw_assert_teacher(p_pass);
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'code', c.code, 'name', c.name,
      'task_count', c.task_count, 'required', c.required, 'points', c.points, 'active', c.active,
      'task_titles', c.task_titles, 'w_rule', c.w_rule,
      'students', (select count(*) from public.hw_students s where s.course_id = c.id)) order by c.name)
    from public.hw_courses c), '[]'::jsonb);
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
                'graded', k.graded_at is not null) from public.hw_checks k where k.course_id = s.course_id and k.sisi = s.sisi),
      'w', (select jsonb_build_object('reason', w.reason, 'created_at', w.created_at)
                from public.hw_w_requests w where w.course_id = s.course_id and w.sisi = s.sisi)
    ) order by s.name, s.sisi)
    from public.hw_students s where s.course_id = p_course), '[]'::jsonb);
end $$;

do $$ declare f text; begin
  foreach f in array array['hw_student_w_info(text,int)', 'hw_student_w_request(text,int,text)',
    'hw_t_w_clear(text,int,text)', 'hw_t_set_w_rule(text,int,text)']
  loop
    execute format('revoke execute on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;

update public.hw_courses set w_rule = coalesce(w_rule,
'МУИС-ийн Бакалаврын сургалтын журмын 16.11.5-д зааснаар W (Withdrew) тэмдэглэгээг оюутан тухайн хичээлийг цаашид судлах боломжгүй болсон эсвэл хангалтгүй судалсан тохиолдолд улирлын шалгалтаас өмнө өөрийн хүсэлтээр тавиулна. W тэмдэглэгээ авсан хичээлийг дахин судлахдаа шинээр үзэх хичээлийн адил бүртгүүлнэ.');
