// La bulle « en train d'écrire »
let dernierSignal = 0;
let finEcrit = null;

function cacherEcrit() {
  clearTimeout(finEcrit);
  document.querySelector('.ecrit')?.remove();
}

function montrerEcrit(chat) {
  if (chat !== actuel || chat.parti) return;
  cacherEcrit();
  const bulle = document.createElement('div');
  bulle.className = 'bulle ecrit';
  bulle.setAttribute('aria-label', 'En train d’écrire');
  bulle.append(...[0, 1, 2].map(() => document.createElement('i')));
  $('messages').append(bulle);
  $('messages').scrollTop = $('messages').scrollHeight;
  finEcrit = setTimeout(cacherEcrit, 3000);
}

// on prévient l'autre au plus une fois par 1,5 seconde, sans envoyer le texte
$('texte').addEventListener('input', () => {
  if (!actuel || actuel.parti || !$('texte').value || Date.now() - dernierSignal < 1500) return;
  dernierSignal = Date.now();
  actuel.canal.send({ type: 'broadcast', event: 'ecrit', payload: {} });
});
