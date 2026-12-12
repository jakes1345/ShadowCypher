function copyPre(btn) {
  const pre = btn.parentElement;
  const text = pre.innerText.replace('copy\n','').replace(/copy$/,'').trim();
  navigator.clipboard.writeText(text).then(() => {
    btn.textContent = 'copied';
    setTimeout(() => btn.textContent = 'copy', 2000);
  });
}
