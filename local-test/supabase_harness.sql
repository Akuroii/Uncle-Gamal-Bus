-- RUN ONLY ON THE DISPOSABLE TEST PROJECT through execute_sql. One transaction that ends with an exception, so nothing persists. Needs real auth.users/auth.identities.
create function pg_temp.chk(p_name text, p_expect text, p_role text, p_key text, p_email text, p_ver boolean, p_commit boolean, p_pre text, p_query text)
returns text language plpgsql as $f$
declare v_uid text; v_res text; v_err text; v_ok boolean := false; v_state text;
begin
  v_uid := case p_key when 'O' then '00000000-0000-0000-0000-0000000000a1' when 'S' then '00000000-0000-0000-0000-0000000000a2'
    when '1' then '00000000-0000-0000-0000-0000000000b1' when '2' then '00000000-0000-0000-0000-0000000000b2'
    when 'X' then '00000000-0000-0000-0000-0000000000c1' when 'T' then '00000000-0000-0000-0000-0000000000c2'
    when 'U' then '00000000-0000-0000-0000-0000000000c3' when 'F' then '00000000-0000-0000-0000-0000000000c4'
    when 'L' then '00000000-0000-0000-0000-0000000000c5' else '' end;
  begin
    perform set_config('request.jwt.claims', json_build_object('sub', nullif(v_uid,''), 'email', p_email, 'role', p_role,
            'user_metadata', json_build_object('email_verified', p_ver))::text, true);
    if p_role <> 'postgres' then perform set_config('role', p_role, true); end if;
    if p_pre is not null then execute p_pre; end if;
    if p_query is not null then execute p_query into v_res; v_res := case v_res when 'true' then 't' when 'false' then 'f' else v_res end; end if;
    if p_commit then execute 'reset role'; return case when p_expect = 'ok' or (p_expect like 'out:%' and v_res = substr(p_expect,5)) then 'PASS' else 'FAIL '||p_name||' expected '||p_expect||' got ok:'||coalesce(v_res,'') end; end if;
    raise exception using errcode = 'P9999', message = coalesce(v_res, '');
  exception when others then
    v_state := sqlstate; v_err := sqlerrm;
  end;
  if v_state = 'P9999' then
    v_ok := p_expect = 'ok' or (p_expect like 'out:%' and v_err = substr(p_expect, 5));
    return case when v_ok then 'PASS' else 'FAIL '||p_name||' expected '||p_expect||' got ok:'||v_err end;
  end if;
  v_ok := p_expect like 'err:%' and v_err ~* substr(p_expect, 5);
  return case when v_ok then 'PASS' else 'FAIL '||p_name||' expected '||p_expect||' got err:'||left(v_err,160) end;
end $f$;

do $do$
declare r record; res text; rep text := ''; npass int := 0; nfail int := 0;
begin
  insert into auth.users (id, email, email_confirmed_at) values
   ('00000000-0000-0000-0000-0000000000a1','owner@test.local',now()), ('00000000-0000-0000-0000-0000000000a2','sup@test.local',now()),
   ('00000000-0000-0000-0000-0000000000b1','m1@test.local',now()), ('00000000-0000-0000-0000-0000000000b2','m2@test.local',now()),
   ('00000000-0000-0000-0000-0000000000c1','stranger@test.local',now()), ('00000000-0000-0000-0000-0000000000c2','sup@test.local',now()),
   ('00000000-0000-0000-0000-0000000000c3','unc@test.local',null), ('00000000-0000-0000-0000-0000000000c4','forge@test.local',now()),
   ('00000000-0000-0000-0000-0000000000c5','link@test.local',now());
  insert into auth.identities (user_id, provider, provider_id, identity_data)
   select id, 'google', id::text, jsonb_build_object('email', email) from auth.users
   where id not in ('00000000-0000-0000-0000-0000000000c3','00000000-0000-0000-0000-0000000000c4','00000000-0000-0000-0000-0000000000c5');
  insert into auth.identities (user_id, provider, provider_id, identity_data) values
   ('00000000-0000-0000-0000-0000000000c3','google','c3','{"email":"unc@test.local"}'),
   ('00000000-0000-0000-0000-0000000000c5','google','c5','{"email":"someone.else@test.local"}');
  insert into public.staff (email, role) values ('owner@test.local','owner'), ('sup@test.local','supervisor'),
   ('unc@test.local','supervisor'), ('forge@test.local','supervisor'), ('link@test.local','supervisor');
  insert into public.faculties (name, active) values ('قديمة', false);
  for r in select * from (values
(1,$q$A1 every public table has RLS enabled$q$,$q$out:0$q$,'postgres','',$q$$q$,false,false,null,$q$select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and not c.relrowsecurity$q$),
(2,$q$A2 anon cannot execute any function in public/app$q$,$q$out:0$q$,'postgres','',$q$$q$,false,false,null,$q$select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','app') and has_function_privilege('anon', p.oid, 'EXECUTE')$q$),
(3,$q$A3 anon has no privilege on any public table$q$,$q$out:0$q$,'postgres','',$q$$q$,false,false,null,$q$select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and has_table_privilege('anon', c.oid, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')$q$),
(4,$q$A4 authenticated has no TRUNCATE/REFERENCES/TRIGGER$q$,$q$out:0$q$,'postgres','',$q$$q$,false,false,null,$q$select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and has_table_privilege('authenticated', c.oid, 'TRUNCATE,REFERENCES,TRIGGER')$q$),
(5,$q$A5 every SECURITY DEFINER function pins search_path$q$,$q$out:0$q$,'postgres','',$q$$q$,false,false,null,$q$select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','app') and p.prosecdef and not exists (select 1 from unnest(coalesce(p.proconfig,'{}'::text[])) c where c like 'search_path=%')$q$),
(6,$q$A6 settings seeded (14 keys)$q$,$q$out:14$q$,'postgres','',$q$$q$,false,false,null,$q$select count(*) from public.settings$q$),
(7,$q$A7 faculties seeded (2 active)$q$,$q$out:2$q$,'postgres','',$q$$q$,false,false,null,$q$select count(*) from public.faculties where active$q$),
(8,$q$B anon cannot select faculties$q$,$q$err:permission denied$q$,'anon','',$q$$q$,false,false,null,$q$select count(*) from public.faculties$q$),
(9,$q$B anon cannot select settings$q$,$q$err:permission denied$q$,'anon','',$q$$q$,false,false,null,$q$select count(*) from public.settings$q$),
(10,$q$B anon cannot select staff$q$,$q$err:permission denied$q$,'anon','',$q$$q$,false,false,null,$q$select count(*) from public.staff$q$),
(11,$q$B anon cannot select members$q$,$q$err:permission denied$q$,'anon','',$q$$q$,false,false,null,$q$select count(*) from public.members$q$),
(12,$q$B anon cannot select operating_exceptions$q$,$q$err:permission denied$q$,'anon','',$q$$q$,false,false,null,$q$select count(*) from public.operating_exceptions$q$),
(13,$q$B anon cannot select audit_log$q$,$q$err:permission denied$q$,'anon','',$q$$q$,false,false,null,$q$select count(*) from public.audit_log$q$),
(14,$q$B anon cannot select idempotency_keys$q$,$q$err:permission denied$q$,'anon','',$q$$q$,false,false,null,$q$select count(*) from public.idempotency_keys$q$),
(15,$q$B anon cannot insert faculties$q$,$q$err:permission denied$q$,'anon','',$q$$q$,false,false,$q$insert into public.faculties(name) values ('x')$q$,null),
(16,$q$B anon cannot call get_public_settings$q$,$q$err:permission denied$q$,'anon','',$q$$q$,false,false,null,$q$select public.get_public_settings()$q$),
(17,$q$B anon cannot call register_member$q$,$q$err:permission denied$q$,'anon','',$q$$q$,false,false,null,$q$select public.register_member('Ahmed Ali')$q$),
(18,$q$B anon cannot call claim_staff_account$q$,$q$err:permission denied$q$,'anon','',$q$$q$,false,false,null,$q$select public.claim_staff_account()$q$),
(19,$q$C stranger sees 0 rows in staff$q$,$q$out:0$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select count(*) from public.staff$q$),
(20,$q$C stranger sees 0 rows in settings$q$,$q$out:0$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select count(*) from public.settings$q$),
(21,$q$C stranger sees 0 rows in audit_log$q$,$q$out:0$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select count(*) from public.audit_log$q$),
(22,$q$C stranger sees 0 rows in members$q$,$q$out:0$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select count(*) from public.members$q$),
(23,$q$C stranger sees 0 rows in operating_exceptions$q$,$q$out:0$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select count(*) from public.operating_exceptions$q$),
(24,$q$C stranger cannot insert faculties (RLS)$q$,$q$err:row-level security$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,$q$insert into public.faculties(name) values ('x')$q$,null),
(25,$q$C stranger update on settings affects 0 rows$q$,$q$out:0$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$with u as (update public.settings set value='1' where key='one_way_price' returning 1) select count(*) from u$q$),
(26,$q$C stranger cannot claim staff account$q$,$q$err:no staff invitation$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select public.claim_staff_account()$q$),
(27,$q$C register_member rejects 1-char name$q$,$q$err:members_full_name_check$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select public.register_member('A', null, (select id from public.faculties where name='اقليمي'))$q$),
(28,$q$C register_member rejects bad phone$q$,$q$err:members_phone_check$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select public.register_member('Ahmed Ali','abc', (select id from public.faculties where name='اقليمي'))$q$),
(29,$q$C register_member requires a faculty$q$,$q$err:active faculty is required$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select public.register_member('Ahmed Ali')$q$),
(30,$q$C register_member rejects an inactive faculty$q$,$q$err:active faculty is required$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select public.register_member('Ahmed Ali', null, (select id from public.faculties where not active))$q$),
(31,$q$C register_member rejects an unknown faculty$q$,$q$err:active faculty is required$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select public.register_member('Ahmed Ali', null, gen_random_uuid())$q$),
(32,$q$D M1 registers$q$,$q$ok$q$,'authenticated','1',$q$m1@test.local$q$,true,true,null,$q$select public.register_member('Member One','010 1234-5678', (select id from public.faculties where name='اقليمي'))$q$),
(33,$q$D M1 register is idempotent (same row, no duplicate)$q$,$q$out:1$q$,'authenticated','1',$q$m1@test.local$q$,true,true,$q$select public.register_member('Member One Again')$q$,$q$select count(*) from public.members where auth_user_id='00000000-0000-0000-0000-0000000000b1'$q$),
(34,$q$D M1 phone normalized$q$,$q$out:01012345678$q$,'authenticated','1',$q$m1@test.local$q$,true,false,null,$q$select phone from public.members$q$),
(35,$q$D M2 registers$q$,$q$ok$q$,'authenticated','2',$q$m2@test.local$q$,true,true,null,$q$select public.register_member('Member Two', null, (select id from public.faculties where name='اقليمي'))$q$),
(36,$q$D M1 sees only own row$q$,$q$out:1$q$,'authenticated','1',$q$m1@test.local$q$,true,false,null,$q$select count(*) from public.members$q$),
(37,$q$D M1 sees own name$q$,$q$out:Member One$q$,'authenticated','1',$q$m1@test.local$q$,true,false,null,$q$select full_name from public.members$q$),
(38,$q$D M1 can edit own name$q$,$q$out:1$q$,'authenticated','1',$q$m1@test.local$q$,true,false,null,$q$with u as (update public.members set full_name='Member Uno' where auth_user_id='00000000-0000-0000-0000-0000000000b1' returning 1) select count(*) from u$q$),
(39,$q$D M1 cannot edit M2$q$,$q$out:0$q$,'authenticated','1',$q$m1@test.local$q$,true,false,null,$q$with u as (update public.members set full_name='Hacked' where auth_user_id='00000000-0000-0000-0000-0000000000b2' returning 1) select count(*) from u$q$),
(40,$q$D M1 cannot change own faculty$q$,$q$err:permission denied$q$,'authenticated','1',$q$m1@test.local$q$,true,false,$q$update public.members set faculty_id=(select id from public.faculties where name='زراعي')$q$,null),
(41,$q$D M1 cannot change own status$q$,$q$err:permission denied$q$,'authenticated','1',$q$m1@test.local$q$,true,false,$q$update public.members set status='blocked'$q$,null),
(42,$q$D M1 cannot re-link auth_user_id$q$,$q$err:permission denied$q$,'authenticated','1',$q$m1@test.local$q$,true,false,$q$update public.members set auth_user_id='00000000-0000-0000-0000-0000000000b2'$q$,null),
(43,$q$D M1 cannot insert members directly$q$,$q$err:permission denied$q$,'authenticated','1',$q$m1@test.local$q$,true,false,$q$insert into public.members(full_name) values ('Fake Person')$q$,null),
(44,$q$D M1 cannot delete members$q$,$q$err:permission denied$q$,'authenticated','1',$q$m1@test.local$q$,true,false,$q$delete from public.members$q$,null),
(45,$q$D M1 sees 0 rows in staff$q$,$q$out:0$q$,'authenticated','1',$q$m1@test.local$q$,true,false,null,$q$select count(*) from public.staff$q$),
(46,$q$D M1 sees 0 rows in settings$q$,$q$out:0$q$,'authenticated','1',$q$m1@test.local$q$,true,false,null,$q$select count(*) from public.settings$q$),
(47,$q$D M1 sees 0 rows in audit_log$q$,$q$out:0$q$,'authenticated','1',$q$m1@test.local$q$,true,false,null,$q$select count(*) from public.audit_log$q$),
(48,$q$D M1 sees 0 rows in operating_exceptions$q$,$q$out:0$q$,'authenticated','1',$q$m1@test.local$q$,true,false,null,$q$select count(*) from public.operating_exceptions$q$),
(49,$q$D M1 reads public prices via RPC$q$,$q$out:90$q$,'authenticated','1',$q$m1@test.local$q$,true,false,null,$q$select public.get_public_settings()->>'one_way_price'$q$),
(50,$q$D RPC does not leak internal settings$q$,$q$out:f$q$,'authenticated','1',$q$m1@test.local$q$,true,false,null,$q$select public.get_public_settings() ? 'payment_grace_days'$q$),
(51,$q$D M1 cannot read idempotency_keys$q$,$q$err:permission denied$q$,'authenticated','1',$q$m1@test.local$q$,true,false,null,$q$select * from public.idempotency_keys$q$),
(52,$q$E unconfirmed Google account cannot claim$q$,$q$err:verified Google$q$,'authenticated','U',$q$unc@test.local$q$,true,false,null,$q$select public.claim_staff_account()$q$),
(53,$q$E forged user_metadata.email_verified is ignored (no Google identity)$q$,$q$err:verified Google$q$,'authenticated','F',$q$forge@test.local$q$,true,false,null,$q$select public.claim_staff_account()$q$),
(54,$q$E Google identity with a different email cannot claim$q$,$q$err:verified Google$q$,'authenticated','L',$q$link@test.local$q$,true,false,null,$q$select public.claim_staff_account()$q$),
(55,$q$E JWT email claim is not trusted (token says owner@, account is stranger)$q$,$q$err:verified Google|no staff invitation$q$,'authenticated','X',$q$owner@test.local$q$,true,false,null,$q$select public.claim_staff_account()$q$),
(56,$q$E owner claims$q$,$q$out:owner$q$,'authenticated','O',$q$owner@test.local$q$,true,true,null,$q$select (public.claim_staff_account()).role$q$),
(57,$q$E supervisor claims$q$,$q$out:supervisor$q$,'authenticated','S',$q$sup@test.local$q$,true,true,null,$q$select (public.claim_staff_account()).role$q$),
(58,$q$E same row cannot be claimed twice$q$,$q$err:no staff invitation$q$,'authenticated','T',$q$sup@test.local$q$,true,false,null,$q$select public.claim_staff_account()$q$),
(59,$q$E uninvited email cannot claim$q$,$q$err:no staff invitation$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select public.claim_staff_account()$q$),
(60,$q$E claiming is idempotent for the owner of the row$q$,$q$out:supervisor$q$,'authenticated','S',$q$sup@test.local$q$,true,false,null,$q$select (public.claim_staff_account()).role$q$),
(61,$q$F supervisor sees 0 members$q$,$q$out:0$q$,'authenticated','S',$q$sup@test.local$q$,true,false,null,$q$select count(*) from public.members$q$),
(62,$q$F supervisor reads settings (14)$q$,$q$out:14$q$,'authenticated','S',$q$sup@test.local$q$,true,false,null,$q$select count(*) from public.settings$q$),
(63,$q$F supervisor cannot insert faculties$q$,$q$err:row-level security$q$,'authenticated','S',$q$sup@test.local$q$,true,false,$q$insert into public.faculties(name) values ('x')$q$,null),
(64,$q$F supervisor update on settings affects 0 rows$q$,$q$out:0$q$,'authenticated','S',$q$sup@test.local$q$,true,false,null,$q$with u as (update public.settings set value='1' where key='one_way_price' returning 1) select count(*) from u$q$),
(65,$q$F supervisor sees 0 audit rows$q$,$q$out:0$q$,'authenticated','S',$q$sup@test.local$q$,true,false,null,$q$select count(*) from public.audit_log$q$),
(66,$q$F supervisor sees only own staff row$q$,$q$out:1$q$,'authenticated','S',$q$sup@test.local$q$,true,false,null,$q$select count(*) from public.staff$q$),
(67,$q$F supervisor cannot add staff$q$,$q$err:row-level security$q$,'authenticated','S',$q$sup@test.local$q$,true,false,$q$insert into public.staff(email, role) values ('x@test.local','supervisor')$q$,null),
(68,$q$F supervisor cannot promote self$q$,$q$out:0$q$,'authenticated','S',$q$sup@test.local$q$,true,false,null,$q$with u as (update public.staff set role='owner' where auth_user_id='00000000-0000-0000-0000-0000000000a2' returning 1) select count(*) from u$q$),
(69,$q$F supervisor cannot add operating exception$q$,$q$err:row-level security$q$,'authenticated','S',$q$sup@test.local$q$,true,false,$q$insert into public.operating_exceptions(exception_date, kind, reason) values (current_date+5,'closed','x')$q$,null),
(70,$q$G owner adds a faculty and the audit row names the owner$q$,$q$out:1$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$insert into public.faculties(name) values ('كلية جديدة')$q$,$q$select count(*) from public.audit_log where action='faculties.insert' and actor_id='00000000-0000-0000-0000-0000000000a1' and actor_role='owner'$q$),
(71,$q$G owner sets absence grace to 300$q$,$q$ok$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.settings set value='300' where key='outbound_absence_grace_minutes'$q$,null),
(72,$q$G absence grace 301 rejected$q$,$q$err:settings_absence_grace_range$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.settings set value='301' where key='return_absence_grace_minutes'$q$,null),
(73,$q$G absence grace -1 rejected$q$,$q$err:settings_absence_grace_range$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.settings set value='-1' where key='return_absence_grace_minutes'$q$,null),
(74,$q$G absence grace non-number rejected$q$,$q$err:settings_absence_grace_range$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.settings set value='"abc"' where key='return_absence_grace_minutes'$q$,null),
(75,$q$G settings update stamps updated_by$q$,$q$out:t$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.settings set value='95' where key='one_way_price'$q$,$q$select updated_by='00000000-0000-0000-0000-0000000000a1' from public.settings where key='one_way_price'$q$),
(76,$q$G owner adds supervisor; email normalized$q$,$q$out:sup2@test.local$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$insert into public.staff(email, role) values (' Sup2@Test.Local ','supervisor')$q$,$q$select email from public.staff where email like 'sup2%'$q$),
(77,$q$G second active owner rejected (no backup owner)$q$,$q$err:staff_single_active_owner$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$insert into public.staff(email, role) values ('backup@test.local','owner')$q$,null),
(78,$q$G owner cannot deactivate the only owner$q$,$q$err:cannot be demoted$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.staff set active=false where role='owner'$q$,null),
(79,$q$G owner cannot demote self$q$,$q$err:cannot be demoted$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.staff set role='supervisor' where role='owner'$q$,null),
(80,$q$G owner sees both members$q$,$q$out:2$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select count(*) from public.members$q$),
(81,$q$G owner reads audit log$q$,$q$out:t$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select count(*) > 0 from public.audit_log$q$),
(82,$q$G owner cannot UPDATE audit_log$q$,$q$err:permission denied$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.audit_log set action='x'$q$,null),
(83,$q$G owner cannot DELETE audit_log$q$,$q$err:permission denied$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$delete from public.audit_log$q$,null),
(84,$q$G owner adds operating exception$q$,$q$ok$q$,'authenticated','O',$q$owner@test.local$q$,true,true,$q$insert into public.operating_exceptions(exception_date, kind, reason) values (current_date+3,'closed','عطلة')$q$,null),
(85,$q$G exception reason cannot be blank$q$,$q$err:operating_exceptions_reason_check$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$insert into public.operating_exceptions(exception_date, kind, reason) values (current_date+4,'closed','  ')$q$,null),
(86,$q$G duplicate exception date rejected$q$,$q$err:operating_exceptions_date_key$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$insert into public.operating_exceptions(exception_date, kind, reason) values (current_date+3,'extra','dup')$q$,null),
(87,$q$G exception created_by defaults to the owner$q$,$q$out:t$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select created_by='00000000-0000-0000-0000-0000000000a1' from public.operating_exceptions limit 1$q$),
(88,$q$G supervisor cannot delete the exception$q$,$q$out:0$q$,'authenticated','S',$q$sup@test.local$q$,true,false,null,$q$with d as (delete from public.operating_exceptions returning 1) select count(*) from d$q$),
(89,$q$G owner duplicate faculty rejected$q$,$q$err:faculties_name_key$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$insert into public.faculties(name) values ('اقليمي')$q$,null),
(90,$q$G owner cannot delete members or staff$q$,$q$err:permission denied$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$delete from public.members$q$,null),
(91,$q$G owner cannot re-link member accounts directly$q$,$q$err:permission denied$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.members set auth_user_id=null$q$,null),
(92,$q$H superuser UPDATE blocked by trigger$q$,$q$err:append-only$q$,'postgres','',$q$$q$,false,false,$q$update public.audit_log set action='x'$q$,null),
(93,$q$H superuser DELETE blocked by trigger$q$,$q$err:append-only$q$,'postgres','',$q$$q$,false,false,$q$delete from public.audit_log$q$,null),
(94,$q$H superuser TRUNCATE blocked by trigger$q$,$q$err:append-only$q$,'postgres','',$q$$q$,false,false,$q$truncate public.audit_log$q$,null),
(95,$q$H service_role UPDATE blocked$q$,$q$err:append-only$q$,'service_role','',$q$$q$,false,false,$q$update public.audit_log set action='x'$q$,null),
(96,$q$H service_role DELETE blocked$q$,$q$err:append-only$q$,'service_role','',$q$$q$,false,false,$q$delete from public.audit_log$q$,null),
(97,$q$I service_role can insert$q$,$q$ok$q$,'service_role','',$q$$q$,false,false,$q$insert into public.idempotency_keys(actor_id,key,operation,request_hash,outcome) values ('00000000-0000-0000-0000-0000000000b1',gen_random_uuid(),'create_booking','h','accepted')$q$,null),
(98,$q$I same (actor,key) rejected$q$,$q$err:duplicate key$q$,'service_role','',$q$$q$,false,false,$q$insert into public.idempotency_keys(actor_id,key,operation,request_hash,outcome) values ('00000000-0000-0000-0000-0000000000b1','11111111-1111-1111-1111-111111111111','x','h','accepted'); insert into public.idempotency_keys(actor_id,key,operation,request_hash,outcome) values ('00000000-0000-0000-0000-0000000000b1','11111111-1111-1111-1111-111111111111','x','h','accepted')$q$,null),
(99,$q$I bad outcome rejected$q$,$q$err:idempotency_keys_outcome_check$q$,'service_role','',$q$$q$,false,false,$q$insert into public.idempotency_keys(actor_id,key,operation,request_hash,outcome) values ('00000000-0000-0000-0000-0000000000b1',gen_random_uuid(),'x','h','maybe')$q$,null),
(100,$q$J no email/phone/name values in members or staff audit rows$q$,$q$out:0$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select count(*) from public.audit_log where entity_type in ('members','staff') and (coalesce(before::text,'') || coalesce(after::text,'')) ~ '(@|0101|Member)'$q$),
(101,$q$J members insert is audited with an entity id$q$,$q$out:2$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select count(*) from public.audit_log where action='members.insert' and entity_id is not null$q$),
(102,$q$J phone change records the field name but not the values$q$,$q$out:t$q$,'postgres','',$q$$q$,false,false,$q$update public.members set phone='01099999999' where full_name='Member One'$q$,$q$select changed_fields @> array['phone'] and coalesce(after::text,'') !~ '0109' and coalesce(before::text,'') !~ '0101' from public.audit_log where action='members.update' order by id desc limit 1$q$),
(103,$q$J settings change keeps entity id and the non-personal value change$q$,$q$out:one_way_price:95$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.settings set value='95' where key='one_way_price'$q$,$q$select entity_id || ':' || (after->>'value') from public.audit_log where action='settings.update' order by id desc limit 1$q$)
  ) v(n,name,expect,role,key,email,ver,commit,pre,query) order by n loop
    res := pg_temp.chk(r.name, r.expect, r.role, r.key, r.email, r.ver, r.commit, r.pre, r.query);
    if res = 'PASS' then npass := npass + 1; else nfail := nfail + 1; rep := rep || res || E'\n'; end if;
  end loop;
  raise exception E'TOTAL: %  PASS: %  FAIL: %\n%', npass+nfail, npass, nfail, rep;
end $do$;