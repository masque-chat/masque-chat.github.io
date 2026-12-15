// Les noms affichés, et le groupe (4 personnes maximum).
let noms = {};
let cibleSignal = null;
const enGroupe = () => !!actuel?.d.groupe;

const boutonInviter = document.createElement('button');
boutonInviter.textContent = '➕ Inviter';
$('signaler').before(boutonInviter);

function afficherNoms() {
  document.querySelectorAll('.nom').forEach((e) => { e.textContent = noms[e.dataset.slot] || ''; });
  $('chat').classList.toggle('groupe', enGroupe());
}

async function rafraichir(chat) {
  if (chat !== actuel || chat.parti) return;
  const { data } = await db.rpc('membres_de', { p_discussion: chat.d.discussion_id });
  if (!data || chat !== actuel) return;
  chat.d.groupe = data.groupe;
  chat.liste = data.liste;
  noms = Object.fromEntries(data.liste.map((m) => [m.slot, m.pseudo]));
  const autres = data.liste.filter((m) => !m.parti && m.slot !== chat.d.moi).map((m) => m.pseudo);
  if (autres.length) $('lui').textContent = autres.join(', ');
  $('moi').textContent = 'Toi : ' + chat.d.mon_pseudo + (data.groupe ? ` · groupe de ${autres.length + 1}` : '');
  afficherNoms();
}

const ouvrirSeul = ouvrirChat;
ouvrirChat = function (d) {
  ouvrirSeul(d);
  const chat = actuel;
  noms = {};
  $('moi').textContent = 'Toi : ' + d.mon_pseudo;
  afficherNoms();
  rafraichir(chat);
  const minuteur = setInterval(() => (chat === actuel ? rafraichir(chat) : clearInterval(minuteur)), 15000);
};

async function voter(chat, oui) {
  carte.hidden = true;
  const { error } = await db.rpc('inviter', { p_discussion: chat.d.discussion_id, p_oui: oui });
  if (error) { chat.jaiPropose = false; avis(error.message); }
}

boutonInviter.onclick = () => {
  if (!actuel || actuel.parti) return;
  actuel.jaiPropose = true;
  avis('Invitation envoyée. Tout le monde doit accepter.');
  voter(actuel, true);
};

// Messages du site concernant le groupe
function evenement(chat, texte) {
  const [type, pseudo] = texte.split(':');
  if (type === 'invite' && !chat.jaiPropose) {
    montrerCarte('Ajouter un inconnu ?', 'Tout le monde doit accepter.',
      ['Oui', () => voter(chat, true)], ['Non', () => voter(chat, false)]);
  }
  if (type === 'invite_ok') { carte.hidden = true; chat.jaiPropose = false; avis('Recherche d’un nouvel inconnu…'); }
  if (type === 'invite_non') { carte.hidden = true; chat.jaiPropose = false; avis('Invitation refusée.'); }
  if (type === 'arrive') {
    fermerJeu();
    chat.d.groupe = true;
    if (pseudo !== chat.d.mon_pseudo) ajouter(`${pseudo} a rejoint le groupe`, 'note');
    rafraichir(chat);
  }
  if (type === 'part') { ajouter(`${pseudo} a quitté le groupe`, 'note'); rafraichir(chat); }
}

// En groupe : une question pour tous, pas de jeux à deux ni de vocal
const jeuxADeux = $('jeux').onclick;
$('jeux').onclick = async () => {
  if (!enGroupe()) return jeuxADeux();
  const questions = [...CHOIX.map((c) => `Tu préfères : ${c[0]} ou ${c[1]} ?`), ...LIBRES];
  const { error } = await db.rpc('envoyer_message', { p_discussion: actuel.d.discussion_id,
    p_texte: '❓ ' + questions[Math.floor(Math.random() * questions.length)] });
  if (error) avis(error.message);
};
const jeuRecuSeul = jeuRecu;
jeuRecu = (chat, p) => { if (!chat.d.groupe) jeuRecuSeul(chat, p); };
const vocalADeux = $('vocal').onclick;
$('vocal').onclick = () => (enGroupe() ? avis('Le vocal est réservé aux discussions à deux.') : vocalADeux());

// En groupe, on choisit d'abord qui signaler
const signalerSeul = $('signaler').onclick;
$('signaler').onclick = () => {
  cibleSignal = null;
  if (!enGroupe()) return signalerSeul();
  const autres = (actuel.liste || []).filter((m) => m.slot !== actuel.d.moi);
  montrerCarte('Qui veux-tu signaler ?', 'Tu quitteras ensuite le groupe.',
    ...autres.map((m) => [m.pseudo, () => { cibleSignal = m; carte.hidden = true; signalerSeul(); }]),
    ['Annuler', () => { carte.hidden = true; }]);
};
