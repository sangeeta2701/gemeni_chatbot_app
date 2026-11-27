import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gemeni_chatbot_app/api/api_services.dart';
import 'package:gemeni_chatbot_app/constants.dart';
import 'package:gemeni_chatbot_app/hive/chat_history.dart';
import 'package:gemeni_chatbot_app/hive/settings.dart';
import 'package:gemeni_chatbot_app/hive/user_model.dart';
import 'package:gemeni_chatbot_app/models/message.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'package:hive/hive.dart';
import 'package:hive_flutter/adapters.dart';
import 'package:path_provider/path_provider.dart' as path;
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

class ChatProvider extends ChangeNotifier {
  //list of messages
  List<Message> _inChatMessages = [];

  //Page controller
  final PageController _pageController = PageController();

  //list of images
  List<XFile>? _imageFiles = [];

  //index of the current screen
  int _currentIndex = 0;

  //current chatId
  String _currentChatId = '';

  //initilize generative model
  GenerativeModel? _gModel;

  //initialize text model
  GenerativeModel? _textModel;

  //initialize image model
  GenerativeModel? _imageModel;

  //current model
  String _modelType = 'gemeni-pro';

  //loading bool
  bool isLoading = false;

  //getters
  List<Message> get inChatMessages => _inChatMessages;
  PageController get pageController => _pageController;
  List<XFile>? get imageFiles => _imageFiles;
  String get currentChatId => _currentChatId;
  int get currentScreenIndex => _currentIndex;
  GenerativeModel? get model => _gModel;
  GenerativeModel? get textModel => _textModel;
  GenerativeModel? get imageModel => _imageModel;
  String get modelType => _modelType;
  bool get loading => isLoading;

  //setters
  //set inChatMsgs
  Future<void> setInChatMessages({required String chatId}) async {
    //get msgs form hive db
    final messageFromDb = await loadMessagesFromDb(chatId: chatId);
    for (var message in messageFromDb) {
      if (_inChatMessages.contains(message)) {
        print("Message alredy exists");
        continue;
      }
      _inChatMessages.add(message);
    }
    notifyListeners();
  }

  //load msgs from hive db
  Future<List<Message>> loadMessagesFromDb({required String chatId}) async {
    await Hive.openBox('${Constants.chatMessagesBox}$chatId');
    final messageBox = Hive.box('${Constants.chatMessagesBox}$chatId');
    final newData = messageBox.keys.map((e) {
      final message = messageBox.get(e);
      final messageData = Message.fromMap(Map<String, dynamic>.from(message));
      return messageData;
    }).toList();
    notifyListeners();
    return newData;
  }

  //set file list
  void setImageFilelist({required List<XFile> listValue}) {
    _imageFiles = listValue;
    notifyListeners();
  }

  //set the current model
  String setCurrentModel({required String newModel}) {
    _modelType = newModel;
    notifyListeners();
    return newModel;
  }

  //function to set the model based on bool isTextOnly
  Future<void> setModel({required bool isTextOnly}) async {
    if (isTextOnly) {
      _gModel =
          _textModel ??
          GenerativeModel(
            apiKey: ApiService.apiKey,
            model: setCurrentModel(newModel: 'gemeni-pro'),
          );
    } else {
      _gModel =
          _imageModel ??
          GenerativeModel(
            apiKey: ApiService.apiKey,
            model: setCurrentModel(newModel: 'gemeni-pro-vision'),
          );
    }
    notifyListeners();
  }

  //set current page index
  void setCurrentIndex({required int newIndex}) {
    _currentIndex = newIndex;
    notifyListeners();
  }

  //set Current Chat id
  void setCurrentChatId({required String newChatId}) {
    _currentChatId = newChatId;
    notifyListeners();
  }

  //set loading
  void setLoading({required bool newLoading}) {
    isLoading = newLoading;
    notifyListeners();
  }

  //send message to gemeni and get response
  Future<void> sendMessage({
    required String message,
    required bool isTextOnly,
  }) async {
    //set the model
    await setModel(isTextOnly: isTextOnly);

    //set loading
    setLoading(newLoading: true);

    // get the chatId
    String chatId = getChatId();

    //list of history msgs
    List<Content> history = [];

    // get teh chat history
    history = await getHistory(chatId: chatId);

    //get imageUrls
    List<String> imageUrls = getImagesUrls(isTextOnly: isTextOnly);

    //user msg
    final userMessage = Message(
      messageId: '',
      chatId: chatId,
      role: Role.user,
      message: StringBuffer(message),
      imageUrls: imageUrls,
      timeSent: DateTime.now(),
    );

    // add this message to inChatMessage
    inChatMessages.add(userMessage);
    notifyListeners();

    if (currentChatId.isEmpty) {
      setCurrentChatId(newChatId: chatId);
    }

    //send msg to model and wait for response
    await sendMessageAndWaitForResponse(
      message: message,
      isTextOnly: isTextOnly,
      chatId: chatId,
      history: history,
      userMessage: userMessage,
    );
  }

  //send msg and wait for the response
  Future<void> sendMessageAndWaitForResponse({
    required String message,
    required bool isTextOnly,
    required String chatId,
    required List<Content> history,
    required Message userMessage,
  }) async {
    //start the chat session - only send history if its text-only
    final chatSession = _gModel!.startChat(
      history: history.isEmpty || !isTextOnly ? null : history,
    );

    //get content
    final content = await getContent(message: message, isTextOnly: isTextOnly);

    //assistant msg
    final assistantMsg = userMessage.copyWith(
      messageId: '',
      role: Role.assistant,
      message: StringBuffer(),
      timeSent: DateTime.now(),
    );

    //add this msgs to the list of inchatmsgs
    _inChatMessages.add(assistantMsg);
    notifyListeners();

    //send the msg to the model and wait for the response
    chatSession
        .sendMessageStream(content)
        .asyncMap((event) {
          return event;
        })
        .listen((event) {
          _inChatMessages
              .firstWhere((element) =>element.messageId == assistantMsg.messageId && element.role == Role.assistant)
              .message
              .write(event.text);
          notifyListeners();
        }, onDone: () {
          // save msg to hive bd


          //set loading false
          setLoading(newLoading: false);
        },).onError((error, stackTrace){
          // set loading false
          setLoading(newLoading: false);
        });
  }

  Future<Content> getContent({
    required String message,
    required bool isTextOnly,
  }) async {
    if (isTextOnly) {
      //generate text from text-only input
      return Content.text(message);
    } else {
      //generate response from text and img input
      final imageFutures = _imageFiles
          ?.map((imageFiles) => imageFiles.readAsBytes())
          .toList(growable: false);
      final imageBytes = await Future.wait(imageFutures!);

      final prompt = TextPart(message);
      final imgePart = imageBytes
          .map((bytes) => DataPart('image/jpg', Uint8List.fromList(bytes)))
          .toList();

      return Content.model([prompt, ...imgePart]);
    }
  }

  //get the image url
  List<String> getImagesUrls({required bool isTextOnly}) {
    List<String> imageUrls = [];
    if (isTextOnly && imageFiles != null) {
      for (var image in imageFiles!) {
        imageUrls.add(image.path);
      }
    }
    return imageUrls;
  }

  Future<List<Content>> getHistory({required String chatId}) async {
    List<Content> history = [];
    if (currentChatId.isNotEmpty) {
      await setInChatMessages(chatId: chatId);

      for (var message in inChatMessages) {
        if (message.role == Role.user) {
          history.add(Content.text(message.message.toString()));
        } else {
          history.add(Content.model([TextPart(message.message.toString())]));
        }
      }
    }
    return history;
  }

  String getChatId() {
    if (currentChatId.isEmpty) {
      return const Uuid().v4();
    } else {
      return currentChatId;
    }
  }

  //init the hive box
  static initHive() async {
    final dir = await path.getApplicationDocumentsDirectory();
    Hive.init(dir.path);
    await Hive.initFlutter(Constants.gemeniDB);

    //register adapter
    if (!Hive.isAdapterRegistered(0)) {
      Hive.registerAdapter(ChatHistoryAdapter());

      //open the chat history box
      await Hive.openBox<ChatHistory>(Constants.chatHistoryBox);
    }
    if (!Hive.isAdapterRegistered(1)) {
      Hive.registerAdapter(UserModelAdapter());
      await Hive.openBox<UserModel>(Constants.userBox);
    }
    if (!Hive.isAdapterRegistered(2)) {
      Hive.registerAdapter(SettingsAdapter());
      await Hive.openBox<Settings>(Constants.settingsBox);
    }
  }
}
