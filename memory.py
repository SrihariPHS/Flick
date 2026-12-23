"""Lasting preferences. The app owns the list, shows it in Settings, and answers whether it was kept."""
import kit
from kit import tool, Done, Refused

@tool('memory.save','remember a lasting preference or how they like something done, when they ask. note: one short general sentence. app: only for that app',effect=kit.CHANGE,says='Remembering that')
def save(job,note,app=''):
    if job.private:raise Refused('Private mode is on, so nothing is saved.')
    got=job.app('remember',text=' '.join(note.split())[:239],scope=app or 'Everywhere')
    if not got.get('ok'):raise Refused(got.get('said') or 'That was not saved.')
    return Done('I’ll remember: '+got.get('said',note).rstrip('.')+'. You can change it in Settings, Memory.')
