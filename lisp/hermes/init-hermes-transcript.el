;;; init-hermes-transcript.el --- Hermes transcript -*- lexical-binding: t; -*-

(defun my/hermes-insert-detail (original entry &rest args)
       (let ((beg (point)))
            (prog1 (apply original entry args)
                   (add-text-properties beg (point) '(line-prefix "      " wrap-prefix "      "))
                   (when (eq (plist-get entry :role) 'commentary)
                         (put-text-property beg (point) 'face 'my/hermes-terminal-output)))))

(defun my/hermes-fold-detail ()
       "Toggle the innermost disclosure and return to its header."
       (when-let* ((node (hermes-chat--entry-node-at (point)))
                   (entry (ewoc-data node))
                   ((hermes-chat--entry-expanded-p entry)))
                  (let* ((start (ewoc-location node))
                         (output (text-property-any start (line-end-position)
                                                    'action #'my/hermes-toggle-output)))
                        (if output
                            (progn (button-activate (button-at output)) (goto-char output))
                          (goto-char start)
                          (hermes-chat--toggle-entry-expanded (plist-get entry :id))))))

(defun my/hermes-tool-header-p ()
       (when-let* ((node (hermes-chat--entry-node-at (point))))
               (and (eq (plist-get (ewoc-data node) :role) 'tool)
                    (= (line-beginning-position) (ewoc-location node)))))

(defun my/hermes-tab ()
       "Toggle transcript details or use Hermes completion/navigation."
       (interactive)
       (let* ((transcript (< (point) hermes-chat--input-marker))
              (toggle (and transcript
                           (text-property-any (line-beginning-position) (line-end-position)
                                              'action #'hermes-chat--toggle-entry-button))))
             (cond ((and transcript (memq (get-text-property (point) 'invisible)
                                          '(hermes-reasoning hermes-tools)))
                    (my/hermes-fold-detail))
                   (toggle (save-excursion (button-activate (button-at toggle))))
                   ((and transcript (my/hermes-tool-header-p))
                    (message "No expandable tool output on this row"))
                   (t (hermes-chat-tab)))))


(defun my/hermes-jump-tool (backward)
       "Move between tool entries, skipping the current tool's body."
       (let* ((here (and (< (point) hermes-chat--input-marker)
                         (hermes-chat--entry-node-at (point))))
              (step (if backward #'ewoc-prev #'ewoc-next))
              (node (cond (here (funcall step hermes-chat--ewoc here))
                          (backward (ewoc-nth hermes-chat--ewoc -1)))))
             (while (and node (not (eq (plist-get (ewoc-data node) :role) 'tool)))
                    (setq node (funcall step hermes-chat--ewoc node)))
             (if node (goto-char (ewoc-location node))
               (user-error "No %s tool" (if backward "earlier" "later")))))

(defun my/hermes-next-tool ()
       (interactive)
       (my/hermes-jump-tool nil))

(defun my/hermes-previous-tool ()
       (interactive)
       (my/hermes-jump-tool t))

(defun my/hermes-collapse-all ()
       "Include custom disclosures, even those with a single-line summary."
       (interactive)
       (setq my/hermes-open-outputs nil)
       (dolist (node (hermes-chat--ewoc-nodes))
               (let ((entry (ewoc-data node)))
                    (when (hermes-chat--entry-expanded-p entry)
                          (hermes-chat--toggle-entry-expanded (plist-get entry :id))))))

(defun my/hermes-visit-line (path line)
       "Open an existing local file, never a remote path from a tool response."
       (let ((file (expand-file-name path default-directory)))
            (unless (and (not (file-remote-p file)) (file-regular-p file))
                    (user-error "Not a local file: %s" path))
            (find-file-other-window file)
            (goto-char (point-min))
            (forward-line (1- line))))

(defun my/hermes-return ()
       "Visit a source location, otherwise keep Evil's normal RET behaviour."
       (interactive)
       (if-let* ((path (get-text-property (point) 'my/hermes-path))
                 (line (get-text-property (point) 'my/hermes-line)))
                (my/hermes-visit-line path line)
         (call-interactively #'evil-ret)))

(provide 'init-hermes-transcript)
