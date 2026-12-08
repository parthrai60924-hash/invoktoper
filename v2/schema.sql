-- Invoke Topper V2: run once in a new Supabase project.
begin;
create table public.study_tasks (
 id uuid primary key default gen_random_uuid(),
 student uuid not null default auth.uid() references auth.users(id) on delete cascade,
 title text not null check(length(title) between 1 and 200),
 subject text not null check(length(subject) between 1 and 80),
 due date not null, kind text not null check(kind in ('copy','study')),
 evidence text not null default '', report text not null default '',
 submitted_at timestamptz, status text not null default 'pending' check(status in ('pending','submitted','correction','verified')),
 feedback text not null default '', reviewed_at timestamptz, reviewer uuid references auth.users(id)
);
create table public.parent_links (
 student uuid not null references auth.users(id) on delete cascade,
 parent uuid not null references auth.users(id) on delete cascade,
 accepted boolean not null default false, primary key(student,parent), check(student<>parent)
);
create table public.assessments (
 task uuid not null references public.study_tasks(id) on delete cascade,
 phase text not null check(phase in ('dpp','test')),
 questions jsonb not null check(jsonb_typeof(questions)='array' and jsonb_array_length(questions) between 1 and 20),
 primary key(task,phase)
);
create table public.attempts (
 task uuid not null references public.study_tasks(id) on delete cascade,
 phase text not null check(phase in ('dpp','test')),
 score int not null check(score between 0 and 100),
 at timestamptz not null default now(), primary key(task,phase)
);
alter table public.study_tasks enable row level security;
alter table public.parent_links enable row level security;
alter table public.assessments enable row level security;
alter table public.attempts enable row level security;
revoke all on public.study_tasks,public.parent_links,public.assessments,public.attempts from anon,authenticated;
grant select on public.study_tasks,public.parent_links,public.attempts to authenticated;
create policy link_read on public.parent_links for select to authenticated using(auth.uid() in(student,parent));
create policy task_read on public.study_tasks for select to authenticated using(student=auth.uid() or exists(select 1 from public.parent_links l where l.student=study_tasks.student and l.parent=auth.uid() and l.accepted));
create policy attempt_read on public.attempts for select to authenticated using(exists(select 1 from public.study_tasks t where t.id=attempts.task));
create function public.link_parent(p uuid) returns void language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or p=auth.uid() then raise exception 'Invalid account'; end if;
 insert into public.parent_links(student,parent) values(auth.uid(),p) on conflict do nothing;
end $$;
create function public.accept_link(s uuid) returns void language plpgsql security definer set search_path='' as $$
begin
 update public.parent_links set accepted=true where student=s and parent=auth.uid();
 if not found then raise exception 'Invitation not found'; end if;
end $$;
create function public.unlink(s uuid,p uuid) returns void language plpgsql security definer set search_path='' as $$
begin delete from public.parent_links where student=s and parent=p and auth.uid() in(student,parent); end $$;
create function public.add_task(t text,s text,d date,k text) returns uuid language plpgsql security definer set search_path='' as $$
declare result uuid; begin
 insert into public.study_tasks(student,title,subject,due,kind) values(auth.uid(),t,s,d,k) returning id into result;
 return result;
end $$;
-- Private storage; path must start with student UUID, no public links.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types) values('study-evidence','study-evidence',false,5000000,array['image/jpeg','image/png','image/webp']);
create policy own_upload on storage.objects for insert to authenticated with check(bucket_id='study-evidence' and (storage.foldername(name))[1]=auth.uid()::text);
create policy own_read on storage.objects for select to authenticated using(bucket_id='study-evidence' and ((storage.foldername(name))[1]=auth.uid()::text or exists(select 1 from public.study_tasks t join public.parent_links l on l.student=t.student where t.evidence=storage.objects.name and t.status in ('submitted','verified') and l.parent=auth.uid() and l.accepted)));
create policy own_delete on storage.objects for delete to authenticated using(bucket_id='study-evidence' and (storage.foldername(name))[1]=auth.uid()::text and not exists(select 1 from public.study_tasks t where t.evidence=storage.objects.name and t.status in ('submitted','verified')));
create function public.submit_work(i uuid,e text,r text) returns void language plpgsql security definer set search_path='' as $$
declare t public.study_tasks; begin
 select * into t from public.study_tasks where id=i and student=auth.uid() for update;
 if not found or t.status='verified' then raise exception 'Task unavailable'; end if;
 if length(coalesce(r,''))>5000 then raise exception 'Report too long'; end if;
 if t.kind='copy' and (e is null or e='' or not exists(select 1 from storage.objects o where o.bucket_id='study-evidence' and o.name=e and split_part(e,'/',1)=auth.uid()::text and split_part(e,'/',2)=i::text)) then raise exception 'Upload evidence first'; end if;
 if t.kind='study' and (select count(*) from public.attempts a where a.task=i and a.score>=80)<>2 then raise exception 'Pass both DPP and test first'; end if;
 update public.study_tasks set evidence=coalesce(e,''),report=coalesce(r,''),status='submitted',submitted_at=now(),feedback='',reviewed_at=null,reviewer=null where id=i;
end $$;
create function public.set_quiz(i uuid,p text,q jsonb) returns void language plpgsql security definer set search_path='' as $$
declare x jsonb; begin
 perform 1 from public.study_tasks t join public.parent_links l on l.student=t.student where t.id=i and t.kind='study' and t.status in ('pending','correction') and l.parent=auth.uid() and l.accepted for update of t;
 if not found then raise exception 'Linked reviewer only'; end if;
 if jsonb_typeof(q)<>'array' or jsonb_array_length(q) not between 1 and 20 then raise exception 'Invalid quiz'; end if;
 for x in select value from jsonb_array_elements(q) loop
 if jsonb_typeof(x->'question') is distinct from 'string' or jsonb_typeof(x->'answer') is distinct from 'string' or length(trim(x->>'question'))=0 or length(trim(x->>'answer'))=0 then raise exception 'Invalid question'; end if;
 end loop;
 insert into public.assessments values(i,p,q) on conflict(task,phase) do update set questions=excluded.questions;
 delete from public.attempts where task=i and phase=p;
end $$;
create function public.get_quiz(i uuid,p text) returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; begin
 if not exists(select 1 from public.study_tasks where id=i and student=auth.uid() and status in ('pending','correction')) then raise exception 'Task unavailable'; end if;
 select jsonb_agg(jsonb_build_object('question',v->>'question') order by n) into result from public.assessments a cross join lateral jsonb_array_elements(a.questions) with ordinality as z(v,n) where a.task=i and a.phase=p;
 return coalesce(result,'[]'::jsonb);
end $$;
create function public.grade_quiz(i uuid,p text,answers jsonb) returns integer language plpgsql security definer set search_path='' as $$
declare q jsonb; n int; result int; begin
 perform 1 from public.study_tasks where id=i and student=auth.uid() and status in ('pending','correction') for update;
 if not found then raise exception 'Task unavailable'; end if;
 select questions into q from public.assessments where task=i and phase=p;
 if q is null or jsonb_typeof(answers)<>'array' or jsonb_array_length(answers)<>jsonb_array_length(q) then raise exception 'Invalid answers'; end if;
 n:=jsonb_array_length(q);
 select round(100.0*count(*)/n)::int into result from jsonb_array_elements(q) with ordinality z(v,k) where lower(trim(v->>'answer'))=lower(trim(answers->>(k::int-1)));
 insert into public.attempts(task,phase,score) values(i,p,result) on conflict(task,phase) do update set score=excluded.score,at=now();
 return result;
end $$;
create function public.review_work(i uuid,approve boolean,f text) returns void language plpgsql security definer set search_path='' as $$
declare t public.study_tasks; begin
 select * into t from public.study_tasks where id=i and status='submitted' for update;
 if not found or not exists(select 1 from public.parent_links l where l.student=t.student and l.parent=auth.uid() and l.accepted) then raise exception 'Linked reviewer only'; end if;
 if length(trim(coalesce(f,''))) not between 1 and 2000 then raise exception 'Feedback required'; end if;
 if approve and t.kind='copy' and not exists(select 1 from storage.objects o where o.bucket_id='study-evidence' and o.name=t.evidence) then raise exception 'Evidence unavailable'; end if;
 if approve and t.kind='study' and (select count(*) from public.attempts a where a.task=i and a.score>=80)<>2 then raise exception 'Assessments incomplete'; end if;
 update public.study_tasks set status=case when approve then 'verified' else 'correction' end,feedback=f,reviewer=auth.uid(),reviewed_at=now() where id=i;
end $$;
revoke execute on function public.link_parent(uuid),public.accept_link(uuid),public.unlink(uuid,uuid),public.add_task(text,text,date,text),public.submit_work(uuid,text,text),public.set_quiz(uuid,text,jsonb),public.get_quiz(uuid,text),public.grade_quiz(uuid,text,jsonb),public.review_work(uuid,boolean,text) from public,anon;
grant execute on function public.link_parent(uuid),public.accept_link(uuid),public.unlink(uuid,uuid),public.add_task(text,text,date,text),public.submit_work(uuid,text,text),public.set_quiz(uuid,text,jsonb),public.get_quiz(uuid,text),public.grade_quiz(uuid,text,jsonb),public.review_work(uuid,boolean,text) to authenticated;
commit;
