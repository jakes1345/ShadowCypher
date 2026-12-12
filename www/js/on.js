// Event handlers without inline JavaScript, so the CSP can refuse 'unsafe-inline'.
//
// Markup says data-on-click="navTo('home',this)". A handler file registers that
// exact string with ScOn.add({ "navTo('home',this)": function (event) { ... } }).
// Each element gets a real listener of its own, so `this`, `event`,
// stopPropagation() and `return false` behave as they did in onclick="...".
// A MutationObserver binds markup added later (innerHTML), before it can be clicked.
// site_policy.test.ts fails if a data-on-* value has no registered handler.
(function () {
    'use strict';

    const EVENTS = ['click', 'dblclick', 'input', 'change', 'submit', 'keydown', 'mouseover', 'mouseout'];
    const SELECTOR = EVENTS.map(t => `[data-on-${t}]`).join(',');
    const handlers = Object.create(null);
    const bound = new WeakMap();

    function listener(type) {
        return function (event) {
            const code = this.getAttribute(`data-on-${type}`);
            if (code === null) return;
            const fn = handlers[code];
            if (!fn) {
                console.error(`No handler registered for data-on-${type}="${code}"`);
                return;
            }
            if (fn.call(this, event) === false) event.preventDefault();
        };
    }
    const LISTENERS = Object.fromEntries(EVENTS.map(t => [t, listener(t)]));

    function bindElement(el) {
        let types = bound.get(el);
        for (const t of EVENTS) {
            if (!el.hasAttribute(`data-on-${t}`) || (types && types.has(t))) continue;
            el.addEventListener(t, LISTENERS[t]);
            if (!types) bound.set(el, (types = new Set()));
            types.add(t);
        }
    }

    function bindTree(root) {
        if (root.nodeType !== 1) return;
        if (root.matches(SELECTOR)) bindElement(root);
        for (const el of root.querySelectorAll(SELECTOR)) bindElement(el);
    }

    new MutationObserver(records => {
        for (const r of records) {
            if (r.type === 'attributes') bindElement(r.target);
            else for (const n of r.addedNodes) bindTree(n);
        }
    }).observe(document.documentElement, {
        childList: true,
        subtree: true,
        attributes: true,
        attributeFilter: EVENTS.map(t => `data-on-${t}`),
    });
    bindTree(document.documentElement);

    window.ScOn = Object.freeze({
        add(map) { Object.assign(handlers, map); },
    });
})();
