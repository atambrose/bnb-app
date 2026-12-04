// Breakfast 'n Business: GroupMe bot
// Supabase > Edge Functions > Deploy a new function > Via Editor. Name it: groupme
// Paste this whole file, click Deploy, then turn OFF "Verify JWT" for this function.
// Needs one secret: GROUPME_TOKEN (any long made-up password, also used in the bot's callback URL).

import { createClient } from 'npm:@supabase/supabase-js@2';

const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
const TOKEN = Deno.env.get('GROUPME_TOKEN') ?? '';

type Member = { id: string; name: string; nick: string | null; groupme_user_id: string | null };

const norm = (s: string) =>
  (s || '').toLowerCase().normalize('NFKD').replace(/[^a-z ]/g, '').replace(/\s+/g, ' ').trim();
const lastName = (m: Member) => norm(m.name).split(' ').slice(-1)[0];
const firstName = (m: Member) => norm(m.name).split(' ')[0];

function findByName(list: Member[], raw: string): Member | null {
  const q = norm(raw);
  if (!q) return null;
  const tries: ((m: Member) => boolean)[] = [
    (m) => norm(m.name) === q,
    (m) => !!m.nick && `${norm(m.nick)} ${lastName(m)}` === q,
    (m) => firstName(m) === q || (!!m.nick && norm(m.nick) === q),
    (m) => norm(m.name).startsWith(q),
  ];
  for (const t of tries) {
    const hits = list.filter(t);
    if (hits.length === 1) return hits[0];
  }
  return null;
}

const say = (msg: string) => sb.rpc('groupme_post', { msg });
const autoOn = async (key: string) =>
  ((await sb.from('groupme_autos').select('enabled').eq('key', key).maybeSingle()).data?.enabled) ?? false;
const chicagoToday = () => new Date().toLocaleDateString('en-CA', { timeZone: 'America/Chicago' });

async function handleCommand(msg: any, text: string) {
  const { data } = await sb.from('members').select('id,name,nick,groupme_user_id').eq('active', true);
  const list = (data ?? []) as Member[];
  const uid = msg.user_id ? String(msg.user_id) : '';
  let sender = list.find((m) => uid && m.groupme_user_id === uid) ?? findByName(list, msg.name);
  if (!sender) {
    await say(`Sorry ${msg.name}, I couldn't match your GroupMe name to a member. Make your GroupMe name match your name in the app, then try again.`);
    return;
  }
  if (uid && sender.groupme_user_id !== uid) await sb.from('members').update({ groupme_user_id: uid }).eq('id', sender.id);

  const ref = text.match(/^\/ref\s+(.+?)\s+[-–—:]\s+(.+)$/is);
  if (/^\/ref\b/i.test(text)) {
    if (!ref) { await say('To pass a referral, type: /ref Member Name - who it is and what they need'); return; }
    const target = findByName(list, ref[1]);
    if (!target) { await say(`I couldn't find a member named "${ref[1]}". Try their full name.`); return; }
    if (target.id === sender.id) { await say("You can't pass a referral to yourself."); return; }
    const { error } = await sb.from('referrals').insert({ from_member: sender.id, to_member: target.id, prospect: ref[2].slice(0, 200) });
    if (error) { await say('That referral did not save. Try again in the app.'); return; }
    if (await autoOn('logged')) await say(`Logged: referral from ${sender.name} to ${target.name}. ${target.name.split(' ')[0]}, update it in the app once you connect.`);
    return;
  }

  const one = text.match(/^\/121\s+(.+)$/is);
  if (/^\/121\b/i.test(text)) {
    if (!one) { await say('To log a one-to-one, type: /121 Member Name'); return; }
    const target = findByName(list, one[1]);
    if (!target) { await say(`I couldn't find a member named "${one[1].trim()}". Try their full name.`); return; }
    if (target.id === sender.id) { await say('A one-to-one needs two different members.'); return; }
    const { error } = await sb.from('one_to_ones').insert({ member_a: sender.id, member_b: target.id, met_on: chicagoToday(), created_by: sender.id });
    if (error) { await say('That one-to-one did not save. Try again in the app.'); return; }
    if (await autoOn('logged')) await say(`Logged: one-to-one between ${sender.name} and ${target.name}.`);
  }
}

Deno.serve(async (req) => {
  const url = new URL(req.url);
  if (!TOKEN || url.searchParams.get('token') !== TOKEN) return new Response('unauthorized', { status: 401 });
  if (req.method !== 'POST') return new Response('ok');
  let msg: any;
  try { msg = await req.json(); } catch { return new Response('bad request', { status: 400 }); }
  if (!msg?.id || msg.system) return new Response('ok');

  await sb.from('groupme_messages').upsert({
    id: String(msg.id),
    sender_name: msg.name ?? '',
    sender_type: msg.sender_type ?? 'user',
    user_id: msg.user_id ? String(msg.user_id) : null,
    avatar_url: msg.avatar_url ?? null,
    text: msg.text ?? '',
    created_at: new Date((Number(msg.created_at) || Date.now() / 1000) * 1000).toISOString(),
  });

  const text = String(msg.text ?? '').trim();
  if (msg.sender_type === 'user' && /^\/(ref|121)\b/i.test(text)) {
    try { await handleCommand(msg, text); } catch (e) { console.error(e); }
  }
  return new Response('ok');
});
