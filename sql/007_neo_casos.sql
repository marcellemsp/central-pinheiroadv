-- 007 · Neo: ligar pendências a casos
-- Até aqui o Neo só ligava a pendência ao cliente. Agora criar_pendencia e atualizar_pendencia
-- aceitam o caso (número do processo ou parte do título), e há uma busca de casos (neo_casos).
-- Também passa a ser possível mudar a descrição e marcar ou desmarcar o prazo fatal pelo Neo.

-- Acha um caso ativo pelo número ou pelo título, opcionalmente dentro de um cliente.
-- Número igual vence; se sobrar mais de um candidato, levanta erro com as opções para o Neo perguntar.
create or replace function privado.neo_achar_caso(p_caso text, p_emp uuid default null)
returns public.casos language plpgsql stable security definer set search_path = '' as $$
declare
  v public.casos;
  v_n int;
  v_opcoes text;
  v_txt text := nullif(trim(p_caso), '');
  v_dig text := regexp_replace(coalesce(trim(p_caso), ''), '\D', '', 'g');
begin
  if v_txt is null then return null; end if;

  -- 1) número exato (com ou sem pontuação), ou id
  select * into v from public.casos c
   where c.exclusao_id is null and (p_emp is null or c.empresa_id = p_emp)
     and (c.id::text = v_txt or (length(v_dig) >= 6 and regexp_replace(coalesce(c.numero, ''), '\D', '', 'g') = v_dig))
   limit 1;
  if v.id is not null then return v; end if;

  -- 2) parte do título, do número ou do nome do cliente
  select count(*) into v_n from public.casos c left join public.empresas e on e.id = c.empresa_id
   where c.exclusao_id is null and c.ativo and (p_emp is null or c.empresa_id = p_emp)
     and (c.titulo ilike '%' || v_txt || '%' or c.numero ilike '%' || v_txt || '%'
          or (p_emp is null and (e.nome ilike '%' || v_txt || '%' or e.nome_exibicao ilike '%' || v_txt || '%')));
  if v_n = 1 then
    select c.* into v from public.casos c left join public.empresas e on e.id = c.empresa_id
     where c.exclusao_id is null and c.ativo and (p_emp is null or c.empresa_id = p_emp)
       and (c.titulo ilike '%' || v_txt || '%' or c.numero ilike '%' || v_txt || '%'
            or (p_emp is null and (e.nome ilike '%' || v_txt || '%' or e.nome_exibicao ilike '%' || v_txt || '%')));
    return v;
  end if;
  if v_n = 0 then
    raise exception 'caso não encontrado: "%". Use buscar_casos para ver as opções.', v_txt;
  end if;
  select string_agg(coalesce(c.numero || ' · ', '') || c.titulo, ' | ' order by c.titulo) into v_opcoes
    from public.casos c left join public.empresas e on e.id = c.empresa_id
   where c.exclusao_id is null and c.ativo and (p_emp is null or c.empresa_id = p_emp)
     and (c.titulo ilike '%' || v_txt || '%' or c.numero ilike '%' || v_txt || '%'
          or (p_emp is null and (e.nome ilike '%' || v_txt || '%' or e.nome_exibicao ilike '%' || v_txt || '%')));
  raise exception 'mais de um caso para "%": %. Informe o número do processo ou um trecho mais específico do título.', v_txt, v_opcoes;
end;
$$;
revoke all on function privado.neo_achar_caso(text, uuid) from public, anon, authenticated;

-- Busca de casos para o Neo escolher onde lançar a pendência.
create or replace function public.neo_casos(p_chave text, p_busca text default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform privado.neo_exigir(p_chave);
  return coalesce((
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'id', c.id, 'numero', c.numero, 'titulo', c.titulo, 'area', c.area, 'situacao', c.situacao,
      'cliente', coalesce(e.nome_exibicao, e.nome))) order by coalesce(e.nome_exibicao, e.nome), c.titulo)
    from public.casos c left join public.empresas e on e.id = c.empresa_id
    where c.exclusao_id is null and c.ativo
      and (nullif(trim(p_busca), '') is null or c.titulo ilike '%' || trim(p_busca) || '%' or c.numero ilike '%' || trim(p_busca) || '%'
           or e.nome ilike '%' || trim(p_busca) || '%' or e.nome_exibicao ilike '%' || trim(p_busca) || '%')
  ), '[]');
end;
$$;

drop function if exists public.neo_criar(text, text, date, boolean, text, text, text);
drop function if exists public.neo_atualizar(text, uuid, text, date, text);

create or replace function public.neo_criar(p_chave text, p_titulo text, p_prazo date default null, p_prazo_fatal boolean default false,
  p_situacao text default 'a_fazer', p_descricao text default null, p_cliente text default null, p_caso text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v public.caso_pendencias;
  v_emp uuid;
  v_caso public.casos;
begin
  perform privado.neo_exigir(p_chave);
  if coalesce(trim(p_titulo), '') = '' then raise exception 'título vazio'; end if;
  if nullif(trim(p_cliente), '') is not null then
    select id into v_emp from public.empresas where exclusao_id is null and (nome ilike trim(p_cliente) || '%' or nome_exibicao ilike trim(p_cliente) || '%')
      order by ativo desc, nome limit 1;
  end if;
  if nullif(trim(p_caso), '') is not null then
    -- o caso manda: o cliente da pendência passa a ser o do caso
    v_caso := privado.neo_achar_caso(p_caso, v_emp);
    v_emp := v_caso.empresa_id;
  elsif v_emp is null and nullif(trim(p_cliente), '') is not null then
    insert into public.empresas (nome) values (trim(p_cliente)) returning id into v_emp;
  end if;
  insert into public.caso_pendencias (titulo, prazo, fatal, status, descricao, empresa_id, caso_id, tipo, responsavel)
  values (trim(p_titulo), p_prazo, coalesce(p_prazo_fatal, false), coalesce(p_situacao, 'a_fazer'), p_descricao, v_emp, v_caso.id, 'analise', 'Marcelle')
  returning * into v;
  insert into public.pendencia_eventos (pendencia_id, caso_id, empresa_id, autor, acao) values (v.id, v.caso_id, v_emp, 'Neo', 'criou pelo Neo');
  return privado.neo_pendencia_json(v);
end;
$$;

create or replace function public.neo_atualizar(p_chave text, p_id uuid, p_situacao text default null, p_prazo date default null, p_titulo text default null,
  p_caso text default null, p_descricao text default null, p_prazo_fatal boolean default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v public.caso_pendencias;
  v_caso public.casos;
begin
  perform privado.neo_exigir(p_chave);
  if nullif(trim(p_caso), '') is not null then
    v_caso := privado.neo_achar_caso(p_caso, null);
  end if;
  update public.caso_pendencias set
    status = coalesce(p_situacao, status),
    prazo = coalesce(p_prazo, prazo),
    titulo = coalesce(nullif(trim(p_titulo), ''), titulo),
    descricao = coalesce(p_descricao, descricao),
    fatal = coalesce(p_prazo_fatal, fatal),
    caso_id = coalesce(v_caso.id, caso_id),
    empresa_id = coalesce(v_caso.empresa_id, empresa_id),
    atualizado_em = now()
  where id = p_id and exclusao_id is null
  returning * into v;
  if v.id is null then raise exception 'pendência não encontrada'; end if;
  insert into public.pendencia_eventos (pendencia_id, caso_id, empresa_id, autor, acao)
    values (v.id, v.caso_id, v.empresa_id, 'Neo', 'atualizou pelo Neo' || coalesce(' · ' || p_situacao, '') || case when v_caso.id is not null then ' · ligou ao caso' else '' end);
  return privado.neo_pendencia_json(v);
end;
$$;

revoke all on function public.neo_casos(text, text) from public, authenticated;
revoke all on function public.neo_criar(text, text, date, boolean, text, text, text, text) from public, authenticated;
revoke all on function public.neo_atualizar(text, uuid, text, date, text, text, text, boolean) from public, authenticated;
grant execute on function public.neo_casos(text, text) to anon;
grant execute on function public.neo_criar(text, text, date, boolean, text, text, text, text) to anon;
grant execute on function public.neo_atualizar(text, uuid, text, date, text, text, text, boolean) to anon;
