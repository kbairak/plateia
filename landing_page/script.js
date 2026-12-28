(() => {
  'use strict';

  const reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)');

  /* ------------------------------------------------------------------------
     Sticky header shadow
     ------------------------------------------------------------------------ */
  const header = document.querySelector('.site-header');
  const syncHeader = () => {
    if (header) header.classList.toggle('is-scrolled', window.scrollY > 8);
  };
  window.addEventListener('scroll', syncHeader, { passive: true });
  syncHeader();

  /* ------------------------------------------------------------------------
     Scroll reveal
     ------------------------------------------------------------------------ */
  const revealEls = Array.from(document.querySelectorAll('.reveal'));
  if (!('IntersectionObserver' in window) || reduceMotion.matches) {
    revealEls.forEach((el) => el.classList.add('is-visible'));
  } else {
    const observer = new IntersectionObserver(
      (entries) => {
        entries.forEach((entry) => {
          if (!entry.isIntersecting) return;
          entry.target.classList.add('is-visible');
          observer.unobserve(entry.target);
        });
      },
      { threshold: 0.12, rootMargin: '0px 0px -36px 0px' },
    );
    revealEls.forEach((el) => observer.observe(el));
  }

  /* ------------------------------------------------------------------------
     Placeholder links: show a helpful toast instead of a dead navigation
     ------------------------------------------------------------------------ */
  const linkToast = document.getElementById('link-toast');
  let linkToastTimer = 0;
  const placeholderMessages = {
    app: 'Placeholder app link — add the live Plateia URL before publishing.',
  };

  document.querySelectorAll('[data-placeholder-link]').forEach((link) => {
    link.addEventListener('click', (event) => {
      event.preventDefault();
      if (!linkToast) return;
      linkToast.textContent =
        placeholderMessages[link.dataset.placeholderLink] || placeholderMessages.app;
      linkToast.classList.add('is-visible');
      window.clearTimeout(linkToastTimer);
      linkToastTimer = window.setTimeout(() => linkToast.classList.remove('is-visible'), 3400);
    });
  });

  /* ------------------------------------------------------------------------
     Hero swipe deck
     ------------------------------------------------------------------------ */
  const deck = document.getElementById('deck');
  if (!deck) return;

  const cards = Array.from(deck.querySelectorAll('.note-card'));
  const countEl = document.getElementById('deck-count');
  const feedbackEl = document.getElementById('deck-feedback');
  const tabs = Array.from(document.querySelectorAll('.stage-tab'));
  const deckButtons = Array.from(document.querySelectorAll('[data-deck]'));
  const total = cards.length;
  if (!total) return;

  let current = 0;
  let busy = false;
  let feedbackTimer = 0;
  let drag = null;

  function renderDeck() {
    cards.forEach((card, index) => {
      const pos = (index - current + total) % total;
      const isTop = pos === 0;

      card.dataset.pos = String(pos);
      card.classList.remove('is-dragging', 'is-leaving-yes', 'is-leaving-no', 'is-top');
      card.style.removeProperty('transform');
      card.style.removeProperty('--stamp-yes');
      card.style.removeProperty('--stamp-no');
      card.classList.toggle('is-top', isTop);
      card.setAttribute('aria-hidden', isTop ? 'false' : 'true');
      if (isTop) {
        card.removeAttribute('inert');
      } else {
        card.setAttribute('inert', '');
      }
    });

    if (countEl) countEl.textContent = `${current + 1} of ${total}`;

    const isRemote = cards[current].dataset.remote === 'true';
    tabs.forEach((tab) => {
      tab.classList.toggle('is-active', tab.dataset.tab === (isRemote ? 'remote' : 'near'));
    });
  }

  function showFeedback(message) {
    if (!feedbackEl) return;
    feedbackEl.textContent = message;
    feedbackEl.classList.add('is-visible');
    window.clearTimeout(feedbackTimer);
    feedbackTimer = window.setTimeout(() => feedbackEl.classList.remove('is-visible'), 1900);
  }

  function decide(direction) {
    if (busy) return;
    busy = true;
    drag = null;

    const card = cards[current];
    const leaveClass = direction === 'yes' ? 'is-leaving-yes' : 'is-leaving-no';

    card.classList.remove('is-dragging');
    card.style.removeProperty('transform');
    card.classList.add(leaveClass);

    showFeedback(direction === 'yes' ? 'Saved to Interested' : 'Skipped — no hard feelings');

    const wait = reduceMotion.matches ? 40 : 340;
    window.setTimeout(() => {
      card.classList.remove(leaveClass);
      current = (current + 1) % total;
      busy = false;
      renderDeck();
    }, wait);
  }

  function resetDrag(card) {
    card.classList.remove('is-dragging');
    card.style.removeProperty('transform');
    card.style.removeProperty('--stamp-yes');
    card.style.removeProperty('--stamp-no');
  }

  cards.forEach((card) => {
    card.addEventListener('pointerdown', (event) => {
      if (busy || !card.classList.contains('is-top')) return;
      if (event.pointerType === 'mouse' && event.button !== 0) return;
      if (event.target instanceof Element && event.target.closest('a, button')) return;

      drag = {
        card,
        pointerId: event.pointerId,
        startX: event.clientX,
        startY: event.clientY,
        dx: 0,
        startTime: performance.now(),
      };
      card.classList.add('is-dragging');
      try {
        card.setPointerCapture(event.pointerId);
      } catch {
        /* Pointer capture is best-effort. */
      }
    });

    card.addEventListener('pointermove', (event) => {
      if (!drag || drag.card !== card || drag.pointerId !== event.pointerId) return;

      const dx = event.clientX - drag.startX;
      const dy = event.clientY - drag.startY;
      drag.dx = dx;

      card.style.transform = `translate(${dx}px, ${dy * 0.12}px) rotate(${dx * 0.045}deg)`;
      card.style.setProperty('--stamp-yes', Math.min(1, Math.max(0, dx / 88)).toFixed(2));
      card.style.setProperty('--stamp-no', Math.min(1, Math.max(0, -dx / 88)).toFixed(2));
    });

    const endDrag = (event) => {
      if (!drag || drag.card !== card || drag.pointerId !== event.pointerId) return;

      const elapsed = Math.max(1, performance.now() - drag.startTime);
      const dx = drag.dx;
      const velocity = dx / elapsed;
      const wantsYes = dx > 88 || (dx > 28 && velocity > 0.55);
      const wantsNo = dx < -88 || (dx < -28 && velocity < -0.55);

      drag = null;
      if (card.hasPointerCapture(event.pointerId)) {
        card.releasePointerCapture(event.pointerId);
      }

      if (wantsYes || wantsNo) {
        decide(wantsYes ? 'yes' : 'no');
      } else {
        resetDrag(card);
      }
    };

    card.addEventListener('pointerup', endDrag);
    card.addEventListener('pointercancel', endDrag);
    card.addEventListener('lostpointercapture', (event) => {
      if (!drag || drag.card !== card || drag.pointerId !== event.pointerId) return;
      drag = null;
      resetDrag(card);
    });
  });

  deckButtons.forEach((button) => {
    button.addEventListener('click', () => {
      decide(button.dataset.deck === 'yes' ? 'yes' : 'no');
    });
  });

  renderDeck();
})();
