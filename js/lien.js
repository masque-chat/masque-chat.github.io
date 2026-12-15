// « Vous n'êtes plus des inconnus » et code de retrouvailles.
let refus = null; // discussion où on a répondu « Pas maintenant »

const carte = document.createElement('div');
carte.id = 'lien';
carte.hidden = true;
$('messages').before(carte);

function montrerCarte(titre, texte, ...boutons) {
  const t = document.createElement('b');
  const p = document.createElement('p');
  t.textContent = titre;
  p.textContent = texte;
  carte.replaceChildren(t, p, ...boutons.map(([nom, action]) => {
    const b = document.createElement('button');
    b.textContent = nom;
    b.onclick = () => action(b);
    return b;
  }));
  carte.hidden = false;
}

async function verifierLien() {
  const chat = actuel;
  if (!chat || chat.parti || refus === chat || !carte.hidden) return;
  const { data } = await db.rpc('proposer_lien', { p_discussion: chat.d.discussion_id });
  if (data !== true || chat !== actuel || !carte.hidden) return;
  montrerCarte('Vous n’êtes plus des inconnus', 'Voulez-vous pouvoir vous retrouver ?',
    ['Accepter', async () => {
      carte.hidden = true;
      const { error } = await db.rpc('accepter_lien', { p_discussion: chat.d.discussion_id });
      if (error) avis(error.message);
    }],
    ['Pas maintenant', () => { refus = chat; carte.hidden = true; }]);
}

async function afficherCode(chat) {
  const { data: code } = await db.rpc('voir_code', { p_discussion: chat.d.discussion_id });
  if (!code || chat !== actuel) return;
  montrerCarte(code, 'Note ce code : il ne sera plus affiché. Il marche 7 jours, sur ce même navigateur. Vous avez aussi 3 nouveaux vocaux.',
    ['Copier', (b) => navigator.clipboard.writeText(code).then(() => { b.textContent = 'Copié'; })],
    ['J’ai noté', () => { carte.hidden = true; }]);
}

const vocalSeul = verifierVocal;
verifierVocal = async function () { await vocalSeul(); await verifierLien(); };

const fermerSeul = fermerChat;
fermerChat = function () { carte.hidden = true; return fermerSeul(); };

$('retrouver').onclick = async () => {
  const code = $('code').value.trim();
  if (cherche) return;
  if (!$('majeur').checked) { $('info').textContent = 'Coche d’abord « J’ai 18 ans ou plus ».'; return; }
  if (!code) { $('info').textContent = 'Écris ton code.'; return; }
  cherche = true;
  accueil('En attente de l’autre personne…');
  $('trouver').hidden = true;
  $('annuler').hidden = false;
  try {
    await pret;
    await connecter();
    await db.rpc('quitter');
    while (cherche) {
      const { data, error } = await db.rpc('retrouver', { p_code: code });
      if (error) throw error;
      if (data.erreur) { cherche = false; return accueil(data.erreur); }
      if (!data.attente && cherche) { cherche = false; $('code').value = ''; return ouvrirChat(data); }
      await new Promise((fin) => setTimeout(fin, 2000));
    }
    await db.rpc('quitter');
    accueil();
  } catch (e) {
    cherche = false;
    accueil('Erreur : ' + e.message);
  }
};
