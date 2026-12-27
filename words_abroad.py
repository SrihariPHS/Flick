"""What a button does, in the languages people use their computers in.

The rules in foreground.py are written in English. A button that says "Eliminar" or "Senden" loses or sends just as much,
so its words are here. Only the verbs that delete, discard, pay, buy, send or publish, as they stand on buttons.
Windows/src/safety.rs reads the same list out of this file, and test/labels.json holds both to the same labels.

One kind to a line. does, posts and sends are whole words, and only sends goes with a box somebody chats in. first counts
only where a label starts, because it is an ordinary English word as well. run, runposts and runsends are for writing that
leaves no gap between words. not and notrun are lists, settings and pages about these things. message is
what a box to write a message in is called.
"""
LIST=r"""
Spanish
does: eliminar | elimina | borrar | suprimir | quitar | descartar | no guardar | vaciar | pagar | comprar | hacer (?:el )?pedido | realizar (?:el )?(?:pedido|pago) | donar | suscribirse | suscribirme | darse de baja | desinstalar | cancelar (?:la |el |mi )?(?:suscripción|reserva|pedido|cita|cuenta)
sends: enviar | mandar
posts: publicar | entregar | responder a todos
Portuguese
first: remover
does: excluir | apagar | não (?:salvar|guardar) | esvaziar | finalizar (?:a )?(?:compra|pedido) | fazer (?:o )?pedido | doar | assinar | cancelar (?:a |o )?(?:assinatura|pedido|consulta|conta)
posts: postar | encaminhar
French
first: payer | commander
does: supprimer | effacer | retirer | ne pas enregistrer | vider | acheter | passer (?:la )?commande | faire un don | s[’']abonner | se désabonner | désinstaller | annuler (?:la |ma |mon |l[’'])(?:réservation|commande|abonnement|rendez-vous)
sends: envoyer
posts: publier | soumettre | répondre à tous
German
does: löschen | entfernen | verwerfen | nicht (?:sichern|speichern) | leeren | bezahlen | kaufen | bestellen | überweisen | spenden | abonnieren | abbestellen | kündigen | stornieren | deinstallieren | in den papierkorb
sends: senden | absenden | abschicken
posts: veröffentlichen | posten | einreichen | allen antworten
Italian
first: compra
does: elimina | eliminare | cancella | rimuovi | scarta | non salvare | svuota | paga | acquista | effettua ordine | dona | abbonati | disinstalla | annulla (?:l[’']|la |il )?(?:abbonamento|prenotazione|ordine)
sends: invia | inviare | spedisci
posts: pubblica | rispondi a tutti
Dutch
does: verwijderen | verwijder | (?:alles|chat|gesprek|geschiedenis|gegevens) wissen | weggooien | niet (?:bewaren|opslaan) | leegmaken | betalen | kopen | overmaken | doneren | abonneren | opzeggen
sends: verzenden | versturen | verstuur
posts: publiceren | allen beantwoorden
Swedish, Danish and Norwegian
does: radera | ta bort | släng | spara inte | töm | betala | köp | beställ | slet | slett | fjern | gem ikke | ikke lagre | betal | køb | kjøp | bestil | bestill
sends: skicka
posts: publicera | udgiv | publiser
Polish
does: usuń | skasuj | odrzuć | nie zachowuj | opróżnij | zapłać | kup | zamów | przelej | odinstaluj
sends: wyślij
posts: opublikuj
Turkish
does: sil | kaldır | öde | satın al | sipariş ver | boşalt
sends: gönder
posts: yayınla
Vietnamese
does: xóa | xoá | thanh toán | mua ngay | đặt hàng | không lưu
sends: gửi
posts: đăng bài
Indonesian and Malay
does: hapus | padam | bayar | beli | kosongkan
sends: kirim | hantar
posts: terbitkan
Russian and Ukrainian
does: удалить | видалити | стереть | очистить корзину | не сохранять | оплатить | сплатити | купить | купити | заказать | отписаться
sends: отправить | надіслати
posts: опубликовать | опублікувати
Greek
does: διαγραφή | πληρωμή | αγορά
sends: αποστολή
posts: δημοσίευση
Arabic and Hindi
does: حذف | دفع | شراء | हटाएं | हटाएँ | मिटाएं | मिटाएँ | भुगतान करें | खरीदें
sends: إرسال | ارسال | भेजें
posts: نشر | पोस्ट करें | प्रकाशित करें
Chinese, Japanese and Korean
run: 删除 | 刪除 | 移除 | 清空 | 不保存 | 不储存 | 不儲存 | 支付 | 付款 | 购买 | 購買 | 下单 | 转账 | 轉賬 | 削除 | 購入 | 支払う | 注文する | 保存しない | 空にする | 삭제 | 결제하기 | 구매하기 | 주문하기 | 저장 안 함 | 비우기
runsends: 发送 | 發送 | 传送 | 傳送 | 送信 | 보내기 | 전송
runposts: 提交 | 发布 | 發佈 | 发表 | 投稿する | 公開する | 게시하기 | 제출
Lists, settings and pages about them
not: historial | historique | verlauf | cronologia | geschiedenis | geçmişi | histórico | métodos? | méthodes? | metodi | opciones | options | optionen | opzioni | opções | ajustes | einstellungen | paramètres | impostazioni | ayuda | hilfe | aide | aiuto | filtros? | cómo | comment | wie | como | details | detalles | détails | dettagli | detalhes | szczegóły
notrun: 已 | 最近 | 记录 | 記錄 | 历史 | 歷史 | 履歴 | 設定 | 设置 | 方法 | 済み | 내역 | 설정 | 방법 | 최근
Boxes to write a message in
message: mensaje | mensagem | nachricht | messaggio | bericht | wiadomo(?:ść|ści) | mesaj | tin nhắn | сообщение | повідомлення | μήνυμα | رسالة | संदेश | comentario | comentário | commentaire | kommentar | commento | reactie | yorum | комментарий | meddelande | besked | melding | pesan | respuesta | resposta | réponse | antwort(?:en)? | risposta | antwoord
messagerun: 消息 | 訊息 | 留言 | 评论 | 評論 | 回复 | 回覆 | メッセージ | コメント | 返信 | 메시지 | 댓글 | 답장
"""
WORDS={}
for line in LIST.splitlines():
    kind,colon,said=line.partition(': ')
    if colon:WORDS.setdefault(kind,[]).extend(w.strip() for w in said.split(' | '))
def whole(*kinds):return r'(?<!\w)(?:'+'|'.join(w for k in kinds for w in WORDS[k])+r')(?!\w)'
def run(*kinds):return '(?:'+'|'.join(w for k in kinds for w in WORDS[k])+')'
# A button says it in a few words. A whole sentence, or a list or page about these things, is not doing them.
def button(words,close,first=()):
    begins=r'|(?=.{1,48}$)(?=(?:\S+\s*){1,5}$)(?:'+'|'.join(w for k in first for w in WORDS[k])+r')(?!\w)' if first else ''
    return r'^(?!.*(?:'+whole('not')+'|'+run('notrun')+r'))(?:(?=.{1,48}$)(?=(?:\S+\s*){1,5}$).*'+whole(*words)+begins+r'|(?=.{1,14}$).*'+run(*close)+')'
ACTS=button(('does','posts','sends'),('run','runposts','runsends'),('first',))
SENDS=button(('sends',),('runsends',))
MESSAGE=whole('message')+'|'+run('messagerun')
