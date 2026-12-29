<?php

// Only the explicit Junk and Not Junk actions use this driver; Dovecot still learns from moves.
$config['markasjunk_move_spam'] = false;
$config['markasjunk_move_ham'] = false;
$config['markasjunk_debug'] = false;

// Without the optional token, don't fetch raw messages for the feedback driver.
$config['markasjunk_learning_driver'] = is_readable('/run/secrets/mailu-feedback/label-token') ? 'cmd_learn' : null;
$config['markasjunk_spam_cmd'] = '/usr/local/bin/mailu-roundcube-feedback junk %u %f';
$config['markasjunk_ham_cmd'] = '/usr/local/bin/mailu-roundcube-feedback not_junk %u %f';
