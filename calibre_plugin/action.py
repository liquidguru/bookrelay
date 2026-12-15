from calibre.ebooks.metadata.meta import set_metadata
from calibre.gui2 import Dispatcher, error_dialog, info_dialog
from calibre.gui2.actions import InterfaceAction
from calibre.gui2.threaded_jobs import ThreadedJob
from calibre.utils.config import JSONConfig
from qt.core import QWidget, QFormLayout, QLineEdit

from calibre_plugins.bookrelay.core import send

prefs = JSONConfig('plugins/bookrelay')
prefs.defaults['inbox'] = ''


class Config(QWidget):
    def __init__(self):
        super().__init__()
        self.path = QLineEdit(prefs['inbox'], self)
        self.path.setMinimumWidth(360)
        QFormLayout(self).addRow('Inbox folder', self.path)

    def save(self):
        prefs['inbox'] = self.path.text().strip()


def embed(stream, metadata, fmt):
    set_metadata(stream, metadata, fmt)


class SendToKindle(InterfaceAction):
    name = 'BookRelay'
    action_spec = ('Send to Kindle', 'send.png', 'Send selected books to BookRelay', None)
    action_type = 'current'

    def genesis(self):
        self.qaction.triggered.connect(self.start)

    def start(self):
        ids = tuple(self.gui.library_view.get_selected_ids())
        if not ids:
            return info_dialog(self.gui, self.name, 'Select books first.', show=True)
        args = (self.gui.current_db.new_api, ids, prefs['inbox'], embed)
        job = ThreadedJob('bookrelay', 'Send to Kindle', send, args, {},
                          Dispatcher(self.done), max_concurrent_count=1,
                          killable=False)
        self.gui.job_manager.run_threaded_job(job)

    def done(self, job):
        if job.failed:
            return error_dialog(self.gui, self.name, 'Send failed. Check inbox access.',
                                det_msg=job.details, show=True)
        from html import escape
        info_dialog(self.gui, self.name, escape(job.result).replace('\n', '<br>'), show=True)
