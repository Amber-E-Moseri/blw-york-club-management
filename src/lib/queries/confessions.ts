import { supabase } from '../supabase';
import type { Affirmation as Confession, AffirmationDeclaration as ConfessionDeclaration } from '../../types';
import { shiftDateKey, toLocalDateKey } from '../dates';

// Declaration summary for a list of confessions. Counts come from confession_declaration_counts() (no identities). The
// caller's own declarations come from their own rows only (confession_declarations_read_own). Members never read other
// members' declaration rows (migration 118).
async function withDeclarationSummary(rows: Record<string, unknown>[], userId: string | undefined): Promise<Confession[]> {
  if (rows.length === 0) return [];
  const ids = rows.map((r) => r.id as string);

  const [countsResult, mineResult] = await Promise.all([
    supabase.rpc('confession_declaration_counts', { p_confession_ids: ids }),
    userId
      ? supabase.from('confession_declarations').select('confession_id').eq('user_id', userId).in('confession_id', ids)
      : Promise.resolve({ data: [] as { confession_id: string }[], error: null }),
  ]);
  if (countsResult.error) throw new Error(countsResult.error.message);
  if (mineResult.error) throw new Error(mineResult.error.message);

  const countById = new Map(
    ((countsResult.data ?? []) as { confession_id: string; declaration_count: number | string }[])
      .map((r) => [r.confession_id, Number(r.declaration_count)] as const),
  );
  const mine = new Set(((mineResult.data ?? []) as { confession_id: string }[]).map((r) => r.confession_id));

  return rows.map((row) => ({
    ...(row as unknown as Confession),
    declared_by_me: mine.has(row.id as string),
    declaration_count: countById.get(row.id as string) ?? 0,
  }));
}

export async function fetchConfessionsForDate(date: string): Promise<Confession[]> {
  const userId = (await supabase.auth.getUser()).data.user?.id;

  const { data, error } = await supabase
    .from('confessions')
    .select('*')
    .eq('scheduled_date', date)
    .eq('is_active', true)
    .order('created_at', { ascending: true });

  if (error) throw new Error(error.message);

  return withDeclarationSummary((data ?? []) as Record<string, unknown>[], userId);
}

export async function fetchUpcomingConfessions(days = 7): Promise<Confession[]> {
  const today = toLocalDateKey();
  const until = shiftDateKey(today, days);
  const userId = (await supabase.auth.getUser()).data.user?.id;

  const { data, error } = await supabase
    .from('confessions')
    .select('*')
    .gte('scheduled_date', today)
    .lte('scheduled_date', until)
    .eq('is_active', true)
    .order('scheduled_date', { ascending: true });

  if (error) throw new Error(error.message);

  return withDeclarationSummary((data ?? []) as Record<string, unknown>[], userId);
}

export async function createConfession(input: {
  title: string;
  body: string;
  scheduled_date: string;
  created_by: string;
}): Promise<Confession> {
  const { data, error } = await supabase
    .from('confessions').insert(input).select().single();
  if (error) throw new Error(error.message);
  return data;
}

export async function updateConfession(
  id: string,
  input: Partial<{ title: string; body: string; scheduled_date: string; is_active: boolean }>
): Promise<void> {
  const { error } = await supabase.from('confessions').update(input).eq('id', id);
  if (error) throw new Error(error.message);
}

export async function deleteConfession(id: string): Promise<void> {
  const { error } = await supabase.from('confessions').delete().eq('id', id);
  if (error) throw new Error(error.message);
}

export async function declareConfession(
  confessionId: string,
  userId: string
): Promise<void> {
  const { error } = await supabase
    .from('confession_declarations')
    .upsert({ confession_id: confessionId, user_id: userId });
  if (error) throw new Error(error.message);
}

export async function undeclareConfession(
  confessionId: string,
  userId: string
): Promise<void> {
  const { error } = await supabase
    .from('confession_declarations')
    .delete()
    .match({ confession_id: confessionId, user_id: userId });
  if (error) throw new Error(error.message);
}

export async function fetchDeclarations(confessionId: string): Promise<ConfessionDeclaration[]> {
  const { data, error } = await supabase
    .from('confession_declarations')
    .select('*')
    .eq('confession_id', confessionId);
  if (error) throw new Error(error.message);
  return data ?? [];
}
