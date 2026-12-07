-- Relatórios de comprovantes por fornecedor (controle de reportado / não reportado)
-- Rode no SQL Editor do Supabase. Não altera nem apaga dados existentes (inclusive as tabelas pix_* da versão anterior).

create table if not exists public.payment_reports(
  id uuid primary key default gen_random_uuid(),
  numero bigint generated always as identity,
  supplier_id uuid not null,
  emitido_em timestamptz not null default now(),
  emitido_por uuid default auth.uid(),
  quantidade int not null,
  total numeric(14,2) not null,
  itens jsonb not null   -- cópia fiel do que foi enviado: pagador, data real do pagamento, valor, descrição (sem data de lançamento)
);
alter table public.payment_reports enable row level security;
drop policy if exists "admin le relatorios de comprovantes" on public.payment_reports;
create policy "admin le relatorios de comprovantes" on public.payment_reports for select
  using (exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='admin'));
-- Sem política de insert/update/delete: só a função abaixo grava.

-- Controle interno em cada comprovante: report_id nulo = não reportado; preenchido = reportado.
-- A data de cadastro continua sendo o created_at já existente (uso interno).
alter table public.supplier_payments
  add column if not exists report_id uuid references public.payment_reports(id),
  add column if not exists reported_at timestamptz;
create index if not exists supplier_payments_nao_reportados_idx
  on public.supplier_payments(supplier_id) where report_id is null;

create or replace function public.emitir_relatorio_comprovantes(p_supplier uuid, p_ids uuid[])
returns uuid language plpgsql security definer set search_path=public as $$
declare v_id uuid; v_n int; v_total numeric; v_itens jsonb;
begin
  if not exists(select 1 from profiles where id=auth.uid() and role='admin') then
    raise exception 'Apenas o administrador pode emitir relatórios.';
  end if;
  if p_ids is null or coalesce(array_length(p_ids,1),0)=0 then
    raise exception 'Nenhum comprovante selecionado.';
  end if;
  perform 1 from supplier_payments where id=any(p_ids) for update;
  select count(*), coalesce(sum(valor),0),
         jsonb_agg(jsonb_build_object('id',id,'pagador',pagador_nome,'data',data_pagamento,'valor',valor,'descricao',observacao_funcionario)
                   order by data_pagamento, created_at)
    into v_n, v_total, v_itens
    from supplier_payments
   where id=any(p_ids) and supplier_id=p_supplier and status='aprovado' and report_id is null;
  if v_n <> array_length(p_ids,1) then
    raise exception 'Alguns comprovantes já foram reportados ou não pertencem a este fornecedor. Atualize a tela.';
  end if;
  insert into payment_reports(supplier_id,quantidade,total,itens) values(p_supplier,v_n,v_total,v_itens) returning id into v_id;
  update supplier_payments set report_id=v_id, reported_at=now() where id=any(p_ids);
  return v_id;
end $$;
revoke all on function public.emitir_relatorio_comprovantes(uuid,uuid[]) from public;
grant execute on function public.emitir_relatorio_comprovantes(uuid,uuid[]) to authenticated;
