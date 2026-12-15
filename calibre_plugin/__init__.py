from calibre.customize import InterfaceActionBase


class BookRelay(InterfaceActionBase):
    name = 'BookRelay'
    description = 'Send selected books to a KOReader inbox'
    supported_platforms = ['windows', 'osx', 'linux']
    author = 'BookRelay'
    version = (1, 0, 0)
    minimum_calibre_version = (8, 0, 0)
    actual_plugin = 'calibre_plugins.bookrelay.action:SendToKindle'

    def is_customizable(self):
        return True

    def config_widget(self):
        from calibre_plugins.bookrelay.action import Config
        return Config()

    def save_settings(self, config_widget):
        config_widget.save()
