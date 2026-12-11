-- 008 · pa_prazo: recusa regra desconhecida e corrige os rótulos da prorrogação.
-- Antes, uma regra fora da lista (ex.: 'uteis') caía em silêncio na contagem corrida,
-- e cada dia prorrogado aparecia com o motivo do dia anterior.

-- Motor de prazos. regra: cpc | clt2017 | juizado (dias úteis) · corridos · paf (Decreto 70.235).
create or replace function public.pa_prazo(evento date, dias integer, regra text default 'cpc', tribunal text default 'TJRJ',
  incluir_municipais boolean default false, djen boolean default false)
returns jsonb language plpgsql stable set search_path = '' as $$
declare
  esf text[] := public.pa_esferas(tribunal, incluir_municipais);
  uteis boolean := regra in ('cpc', 'clt2017', 'juizado');
  passos jsonb := '[]';
  pub date := null;
  inicio date := evento;
  d date;
  n int := 0;
  mot text;
  final date;
  pend jsonb;
begin
  if evento is null or coalesce(dias, 0) < 1 then raise exception 'Informe a data e o número de dias.'; end if;
  if regra is null or regra not in ('cpc', 'clt2017', 'juizado', 'corridos', 'paf') then
    raise exception 'Regra de contagem desconhecida: %. Use cpc, clt2017, juizado, corridos ou paf.', regra;
  end if;
  if djen and uteis then
    pub := public.pa_proximo_util(evento + 1, esf);
    passos := passos || jsonb_build_object('data', evento, 'contado', false, 'rotulo', 'Disponibilização');
    d := evento + 1;
    while d < pub loop
      passos := passos || jsonb_build_object('data', d, 'contado', false, 'rotulo', public.pa_nao_util(d, esf));
      d := d + 1;
    end loop;
    passos := passos || jsonb_build_object('data', pub, 'contado', false, 'rotulo', 'Publicação');
    inicio := pub;
  else
    passos := passos || jsonb_build_object('data', evento, 'contado', false, 'rotulo', 'Dia do começo');
  end if;

  d := inicio;
  if uteis then
    while n < dias loop
      d := d + 1;
      mot := public.pa_nao_util(d, esf);
      if mot is null then
        n := n + 1;
        passos := passos || jsonb_build_object('data', d, 'contado', true, 'n', n);
      else
        passos := passos || jsonb_build_object('data', d, 'contado', false, 'rotulo', mot);
      end if;
    end loop;
    final := d;
  else
    -- corridos: o prazo só começa em dia útil no processo administrativo (paf)
    d := inicio + 1;
    if regra = 'paf' then
      while public.pa_nao_util(d, esf) is not null loop
        passos := passos || jsonb_build_object('data', d, 'contado', false, 'rotulo', public.pa_nao_util(d, esf));
        d := d + 1;
      end loop;
    end if;
    while n < dias loop
      n := n + 1;
      passos := passos || jsonb_build_object('data', d, 'contado', true, 'n', n);
      final := d;
      d := d + 1;
    end loop;
    -- vencimento em dia não útil: cada dia pulado leva o próprio motivo
    if public.pa_nao_util(final, esf) is not null then
      loop
        final := final + 1;
        mot := public.pa_nao_util(final, esf);
        exit when mot is null;
        passos := passos || jsonb_build_object('data', final, 'contado', false, 'rotulo', 'prorrogado: ' || mot);
      end loop;
      passos := passos || jsonb_build_object('data', final, 'contado', false, 'rotulo', 'Vencimento prorrogado para o primeiro dia útil');
    end if;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('data', x.data, 'motivo', x.motivo, 'esferas', x.esferas, 'fonte', x.fonte) order by x.data), '[]')
    into pend from public.dias_nao_uteis x
    where x.status = 'pendente' and x.data between evento and final and (cardinality(x.esferas) = 0 or x.esferas && esf);

  return jsonb_build_object('final', final, 'evento', evento, 'publicacao', pub, 'dias', dias, 'regra', regra,
    'tribunal', tribunal, 'esferas', esf, 'incluir_municipais', incluir_municipais, 'djen', djen and uteis,
    'passos', passos, 'pendentes', pend,
    'calendario_atualizado_em', (select max(criado_em) from public.dias_nao_uteis));
end;
$$;
