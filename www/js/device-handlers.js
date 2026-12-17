// Handlers for the data-on-* attributes in www/device.html.
// Each key is the attribute text, exactly. See js/on.js.
ScOn.add({
    "handle('authorize')": function (event) { handle('authorize') },
    "handle('deny')": function (event) { handle('deny') },
});
